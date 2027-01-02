import CryptoKit
import Foundation
import Observation

/// Pairs this phone with the Mac whose QR code was read.
@MainActor
@Observable
final class PiRemotePairing {
    enum Step: Equatable {
        case connecting
        /// The digits both devices show until the owner agrees on the Mac.
        case confirm(String)
        case done(PiRemoteMac)
        case failed(String)
    }

    private struct Verdict: Decodable, Error {
        let type: String
        let label: String?
        let number: String?
        let reason: String?
    }

    private(set) var step = Step.connecting
    /// A paired device answers, not the computer.
    let joins: Bool
    @ObservationIgnored private var task: Task<Void, Never>?

    /// With a proof, the computer lets this app in without an answer of the owner.
    init(_ link: PiRemoteLink, proof: String? = nil, label: String, api: PiRemoteAPI, timing: PiRemoteTiming, connect: @escaping PiRemoteConnect,
         save: @escaping (PiRemoteMac) async throws -> Void) {
        joins = link.joins
        task = Task { [weak self] in
            do {
                let number = PiRemoteJoin.number()
                let own = Curve25519.KeyAgreement.PrivateKey()
                let ticket = try await api.ticket(host: link.host, publicKey: nil)
                try Task.checkCancellation()
                var introduction = ["label": Self.label(label, fallback: ThisDevice.word)]
                if let proof { introduction["proof"] = proof }
                if link.joins { introduction["commit"] = PiRemoteJoin.hex(PiRemoteJoin.commitment(number)) }
                let wire = try await PiRemoteWire.open(
                    connect(ticket), .pairing(secret: link.secret), own: own, expecting: link.key,
                    introduction: JSONEncoder().encode(introduction), joining: link.joins, timing: timing)
                if proof == nil, !link.joins { self?.step = .confirm(Self.digits(wire.hash)) }
                let name = try await Self.verdict(wire, timing, within: proof == nil ? timing.pairing : timing.joining,
                                                  number: link.joins ? number : nil) { self?.step = .confirm($0) }
                try Task.checkCancellation()
                let mac = PiRemoteMac(id: link.host, label: Self.label(name, fallback: "コンピュータ"),
                                      macKey: link.key, privateKey: own.rawRepresentation)
                try await save(mac)
                self?.step = .done(mac)
            } catch {
                guard !Task.isCancelled else { return }
                self?.step = .failed(link.joins ? Self.textJoining(error) : proof == nil ? Self.text(error) : Self.textHere(error))
            }
        }
    }

    func cancel() { task?.cancel() }

    /// Where it ended.
    func end() async -> Step {
        await task?.value
        return step
    }

    nonisolated static func digits(_ hash: Data) -> String {
        let number = hash.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return String(format: "%06u", number % 1_000_000)
    }

    /// A name the server accepts. It refuses the characters of a path.
    static func label(_ name: String, fallback: String = "iPhone") -> String {
        let kept = String(name.filter { BotMacBrief.validLabel(String($0)) || $0 == " " })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let short = String(String.UnicodeScalarView(kept.unicodeScalars.prefix(48)))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return BotMacBrief.validLabel(short) ? short : fallback
    }

    private struct Refused: Error { var busy = false }

    private final class Shown: @unchecked Sendable { var once = false }

    /// With a `number`, the computer first tells its own, and both make the digits.
    private static func verdict(_ wire: PiRemoteWire, _ timing: PiRemoteTiming, within limit: Duration, number: Data?,
                                show: @escaping @MainActor @Sendable (String) -> Void) async throws -> String {
        let timer = Task {
            try await Task.sleep(for: limit)
            wire.close()
        }
        defer { timer.cancel() }
        // Only `run` uses it, one message after the other.
        let shown = Shown()
        do {
            try await wire.run(timing) { data in
                let verdict = try JSONDecoder().decode(Verdict.self, from: data)
                if verdict.type == "join", let number {
                    // A second number would let it try for other digits.
                    guard !shown.once, let other = verdict.number.flatMap(PiRemoteJoin.bytes) else { throw PiRemoteWire.Failure.handshake }
                    shown.once = true
                    wire.send(try JSONEncoder().encode(["number": PiRemoteJoin.hex(number)]))
                    await show(PiRemoteJoin.digits(wire.hash, device: number, computer: other))
                    return
                }
                if number != nil, verdict.type == "paired", !shown.once { throw PiRemoteWire.Failure.handshake }
                if ["paired", "refused"].contains(verdict.type) { throw verdict }
            }
        } catch let verdict as Verdict {
            guard verdict.type == "paired" else { throw Refused(busy: verdict.reason == "busy") }
            return verdict.label ?? ""
        }
        throw PiRemoteClosed()
    }

    private static func textJoining(_ error: Error) -> String {
        switch error {
        case let refused as Refused:
            refused.busy ? "ほかの端末からの依頼を待っているか、失敗が続いたため休んでいます。10分ほど待つか、QR コードで登録してください。"
                : "つなぎ済みの端末で断られたか、3分のうちに許可されませんでした。"
        case let closed as PiRemoteClosed where closed.status == 409 || closed.code == 4001:
            "コンピュータにつながりません。電源が入っていて、pi-remote が動いているか確かめてください。"
        case let closed as PiRemoteClosed where closed.code == 4004: outdated
        case PiRemoteWire.Failure.outdated, PiRemoteWire.Failure.handshake: outdated
        case is PiRemoteClosed: closedEarly
        case PiRemoteWire.Failure.wrongMac: "一覧とは別のコンピュータにつながったため、中止しました。"
        default: text(error)
        }
    }

    private static let closedEarly = "登録が終わる前に接続が切れました。もう一度お試しください。"
    private static let outdated = "このコンピュータは、QR コードなしの登録にまだ対応していません。pi-remote を 0.9.8 以降に更新するか、QR コードで登録してください。"

    private static func textHere(_ error: Error) -> String {
        switch error {
        case let closed as PiRemoteClosed where closed.status == 429: text(closed)
        case is PiRemoteKeychain.Failure, TachyonAPI.APIError.http(404, _, _), TachyonAPI.APIError.http(403, _, _): text(error)
        case is PiRemoteClosed, is Refused, is PiRemoteWire.Failure:
            "このコンピュータの pi-remote から返事がありません。pi-remote が動いているか確かめて、もう一度お試しください。"
        default: error.localizedDescription
        }
    }

    private static func text(_ error: Error) -> String {
        switch error {
        case is Refused: return "コンピュータで登録が断られました。"
        case PiRemoteWire.Failure.wrongMac:
            return "QR コードを表示したコンピュータとは別の相手につながったため、中止しました。"
        case PiRemoteWire.Failure.handshake:
            return "この\(ThisDevice.code)は使えません。コンピュータで新しいコードを表示して、もう一度\(ThisDevice.readCode)ください。"
        case let closed as PiRemoteClosed where closed.status == 409 || closed.code == 4001:
            return "コンピュータにつながりません。QR コードを表示したまま、もう一度お試しください。"
        case let closed as PiRemoteClosed where closed.status == 429:
            return "このコンピュータにつないでいる端末が多すぎます。ほかの端末で画面を閉じてからお試しください。"
        case is PiRemoteClosed:
            return "登録が終わる前に接続が切れました。コンピュータで新しいコードを表示して、もう一度\(ThisDevice.readCode)ください。"
        case is PiRemoteKeychain.Failure: return "この \(ThisDevice.word) に登録を保存できませんでした。もう一度お試しください。"
        case TachyonAPI.APIError.http(404, _, _), TachyonAPI.APIError.http(403, _, _):
            return "このコンピュータは登録できません。コンピュータとこのアプリで、同じアカウントとテナントを使っているか確かめてください。"
        default: return error.localizedDescription
        }
    }
}

/// The Macs of the signed-in account, and the one whose screens are open.
@MainActor
@Observable
final class PiRemoteLibrary {
    enum Route: Hashable {
        case mac(String)
        /// A conversation that starts with its first message.
        case new
        case session(String)
        case computers
        case cloud(String)
        /// Sessions that the person put away.
        case archive
        case allowed
        case usage
    }

    private(set) var macs: [PiRemoteMac] = []
    private(set) var enabled = false
    /// What the server lists. Nil until it answered.
    private(set) var hosts: [PiRemoteHost]?
    private(set) var error: String?
    /// Lists are live only while Workspace is visible and unlocked. Only the
    /// selected Mac subscribes to a session transcript.
    private(set) var connections: [String: PiRemoteConnection] = [:]
    private(set) var connection: PiRemoteConnection?
    @ObservationIgnored private var drafts: [String: [String: String]] = [:]
    /// Photos of the drafts, by computer and session.
    @ObservationIgnored private var imageDrafts: [String: [String: [PiRemoteImage]]] = [:]
    @ObservationIgnored private var attempts = PiRemoteWorkAttempts()
    @ObservationIgnored private var inBackground = false
    var signedIn: Bool { api != nil }
    private(set) var pairing: PiRemotePairing?

    /// The connection to the computer that the app itself runs on.
    enum Here: Equatable {
        /// pi-remote does not run here, or is older than this.
        case absent
        case joining, joined
        /// The person removed it in this app. It comes back only when asked for.
        case left
        case failed(String)
    }
    private(set) var here = Here.absent
    /// Nil on a device that runs no pi-remote.
    @ObservationIgnored private let offer: (() -> PiRemoteOffer?)?
    @ObservationIgnored private var joining: PiRemotePairing?
    @ObservationIgnored private var failedOffer: PiRemoteOffer?

    /// Whether the server and this device can notify at all.
    var canNotify: Bool { serverNotifies && push != nil }
    /// What the person chose, for this account on this device.
    private(set) var wantsNotices = false
    private(set) var noticesProblem: NoticesProblem?
    enum NoticesProblem { case denied, failed }

    var presented = false
    /// The owner of this phone was verified for the screens that are open now.
    private(set) var unlocked = false
    /// Whether opening Workspace asks for the owner. Answers to a computer ask in any case.
    private(set) var asksOwner = true
    let modelShelf: PiRemoteModelShelf
    /// Kept on this device for the account, because it names computers and repositories.
    var choices = WorkChoices() {
        didSet {
            guard choices != oldValue, let choicesKey, let data = try? JSONEncoder().encode(choices) else { return }
            defaults.set(data, forKey: choicesKey)
        }
    }
    private(set) var lockProblem: String?
    var path: [Route] = []

    let verifier: PiRemoteVerifier
    @ObservationIgnored private let makeAPI: () -> PiRemoteAPI?
    @ObservationIgnored private let vault: PiRemoteVault
    @ObservationIgnored private let timing: PiRemoteTiming
    @ObservationIgnored private let connect: PiRemoteConnect
    @ObservationIgnored private var api: PiRemoteAPI?
    @ObservationIgnored private var revision = 0
    private var push: PiRemotePush?
    private var serverNotifies = false
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let moment: () -> PiRemoteEntry.Moment
    @ObservationIgnored private var pushToken: String?
    /// Macs whose server entry has `pushToken`.
    @ObservationIgnored private var subscribed: Set<String> = []
    @ObservationIgnored private var subscribing = false
    /// A tapped notice whose session is not known yet.
    @ObservationIgnored private var wanted: PiRemoteNotice?

    init(vault: PiRemoteVault = PiRemoteKeychain(), verifier: PiRemoteVerifier? = nil, timing: PiRemoteTiming = .init(),
         defaults: UserDefaults = .standard, moment: @escaping () -> PiRemoteEntry.Moment = { .now }, connect: @escaping PiRemoteConnect = { PiRemoteWebSocket(ticket: $0) },
         offer: (() -> PiRemoteOffer?)? = nil, api: @escaping () -> PiRemoteAPI?) {
        self.vault = vault
        self.verifier = verifier ?? PiRemoteVerifier()
        self.timing = timing
        self.defaults = defaults
        modelShelf = PiRemoteModelShelf(defaults: defaults)
        self.moment = moment
        self.connect = connect
        self.offer = offer
        makeAPI = api
        switchAccount()
    }

    /// Whether to offer the screens at all.
    var available: Bool { api != nil && (enabled || !macs.isEmpty || hosts?.isEmpty == false) }

    private var store: PiRemoteStore? { api.map { PiRemoteStore(vault: vault, scope: $0.scope) } }

    /// Drops everything of the account before, including open connections.
    func switchAccount() {
        revision += 1
        // Nil when the app starts. Whoever signs in next is asked.
        let wasSignedIn = signedIn
        if let entryKey { defaults.removeObject(forKey: entryKey) }
        closeAll()
        drafts = [:]
        imageDrafts = [:]
        attempts = PiRemoteWorkAttempts()
        cancelPairing()
        joining?.cancel()
        joining = nil
        failedOffer = nil
        here = .absent
        verifier.clear()
        presented = false
        unlocked = false
        lockProblem = nil
        path = []
        enabled = false
        hosts = nil
        error = nil
        macs = []
        wanted = nil
        serverNotifies = false
        noticesProblem = nil
        pushToken = nil
        subscribed = []
        api = makeAPI()
        if wasSignedIn, !signedIn { defaults.removeObject(forKey: Self.openKey) }
        asksOwner = !defaults.bool(forKey: Self.openKey)
        choices = choicesKey.flatMap { defaults.data(forKey: $0) }.flatMap { try? JSONDecoder().decode(WorkChoices.self, from: $0) } ?? WorkChoices()
        load()
        wantsNotices = noticesKey.map(defaults.bool) ?? false
        followNotices()
    }

    private func load() {
        do { macs = try store?.load() ?? [] } catch { self.error = "登録したコンピュータを読み出せませんでした。" }
    }

    func refresh() async {
        guard let api else { return }
        let current = revision
        do {
            let list = try await api.hosts()
            guard current == revision else { return }
            enabled = list.enabled
            hosts = list.hosts
            serverNotifies = list.notices == true
            follow()
            for mac in macs where !registered(mac) {
                drafts[mac.id] = nil
                imageDrafts[mac.id] = nil
            }
            error = nil
            failedOffer = nil
            Task { await joinHere() }
            await subscribe()
        } catch {
            guard current == revision, !Task.isCancelled else { return }
            self.error = BotLibrary.message(error)
        }
    }

    func host(_ mac: PiRemoteMac) -> PiRemoteHost? { host(mac.id) }
    private func host(_ id: String) -> PiRemoteHost? { hosts?.first { $0.id == id } }

    /// Whether this Mac is the computer the app itself runs on.
    func isLocal(_ mac: PiRemoteMac) -> Bool {
        offer?()?.link.host == mac.id
    }

    /// Whether the server still knows this phone. True until it says otherwise.
    func registered(_ mac: PiRemoteMac) -> Bool {
        hosts == nil || host(mac)?.clients.contains { $0.publicKey == mac.publicKey } == true
    }

    // MARK: - Adding and removing

    func pair(_ link: PiRemoteLink, label: String) {
        cancelPairing()
        pairing = start(link, label: label)
    }

    /// Computers of this account that another device is paired with and this one is not.
    var joinable: [PiRemoteHost] {
        guard enabled, let hosts else { return [] }
        return hosts.filter { host in
            !host.clients.isEmpty && PiRemoteLink(joining: host) != nil
                && !macs.contains { $0.id == host.id && registered($0) }
        }
    }

    /// Asks the devices that are paired with the computer to let this one in.
    func join(_ host: PiRemoteHost, label: String) {
        guard let link = PiRemoteLink(joining: host) else { return }
        pair(link, label: label)
    }

    /// A new device that asks one of the computers, and that this device may let in.
    var joinRequest: PiRemoteJoinRequest? { asked?.joinRequest }
    var joinComputer: String { asked?.mac.label ?? "" }
    private var asked: PiRemoteConnection? { macs.lazy.compactMap { self.connections[$0.id] }.first { $0.joinRequest != nil } }
    var joinProblem: String?

    func answer(_ request: PiRemoteJoinRequest, allow: Bool) {
        guard let connection = connections.values.first(where: { $0.joinRequest == request }) else { return }
        Task { joinProblem = await connection.answer(request, allow: allow, verifier: verifier) }
    }

    private func start(_ link: PiRemoteLink, proof: String? = nil, label: String) -> PiRemotePairing? {
        guard let api else { return nil }
        let current = revision
        return PiRemotePairing(link, proof: proof, label: label, api: api, timing: timing, connect: connect) { [weak self] mac in
            guard let self, current == revision, let store else { throw CancellationError() }
            let old = macs.first { $0.id == mac.id }
            do {
                try store.save(mac)
            } catch {
                try? await Self.unregister(mac, api)
                throw error
            }
            macs = try store.load()
            disconnect(mac.id)
            drafts[mac.id] = nil
            imageDrafts[mac.id] = nil
            subscribed.remove(mac.id)
            leave(mac.id, false)
            // A Mac holds only a few phones, so the key this one replaced must not stay.
            if let old { try? await Self.unregister(old, api) }
            await refresh()
        }
    }

    /// Connects to the computer that the app runs on, which needs no answer there.
    /// Not after the person removed it, unless they ask for it `again`.
    func joinHere(again: Bool = false) async {
        guard let offer, let api, presented, unlocked, !inBackground, joining == nil, pairing == nil else { return }
        guard let found = offer() else { return here = .absent }
        if again { failedOffer = nil }
        if macs.contains(where: { $0.id == found.link.host && $0.macKey == found.link.key && registered($0) }) {
            return here = .joined
        }
        guard again || !left.contains(found.link.host) else { return here = .left }
        guard found != failedOffer else { return }
        if host(found.link.host) == nil {
            // It may have registered after the list was read.
            let current = revision
            guard let list = try? await api.hosts(), current == revision, presented, unlocked, !inBackground,
                  joining == nil, pairing == nil else { return }
            enabled = list.enabled
            hosts = list.hosts
        }
        guard enabled else { return }
        guard host(found.link.host) != nil else {
            failedOffer = found
            return here = .failed("このコンピュータの pi-remote は、別のアカウントかテナントで登録されています。アプリと同じものか確かめてください。")
        }
        guard let attempt = start(found.link, proof: found.proof, label: ThisDevice.name) else { return }
        joining = attempt
        here = .joining
        let end = await attempt.end()
        guard joining === attempt else { return }
        joining = nil
        switch end {
        case .done: here = .joined
        case .failed(let reason):
            failedOffer = found
            here = .failed(reason)
        default: here = .absent
        }
        follow()
    }

    /// Computers that the person removed in this app.
    private var leftKey: String? { api.map { "piRemoteLeft.\($0.scope)" } }
    private var left: [String] { leftKey.flatMap { defaults.stringArray(forKey: $0) } ?? [] }

    private func leave(_ id: String, _ leaves: Bool) {
        guard let leftKey, leaves != left.contains(id) else { return }
        defaults.set(leaves ? left + [id] : left.filter { $0 != id }, forKey: leftKey)
    }

    func cancelPairing() {
        pairing?.cancel()
        pairing = nil
    }

    func remove(_ mac: PiRemoteMac) async throws {
        guard let api, let store else { return }
        let current = revision
        try await Self.unregister(mac, api)
        guard current == revision else { return }
        leave(mac.id, true)
        disconnect(mac.id)
        drafts[mac.id] = nil
        imageDrafts[mac.id] = nil
        subscribed.remove(mac.id)
        try store.remove(mac.id)
        macs = try store.load()
        await refresh()
    }

    private static func unregister(_ mac: PiRemoteMac, _ api: PiRemoteAPI) async throws {
        let host = try await api.hosts().hosts.first { $0.id == mac.id }
        guard let client = host?.clients.first(where: { $0.publicKey == mac.publicKey }) else { return }
        try await api.unpair(host: mac.id, client: client.id)
    }

    // MARK: - Notices

    private var noticesKey: String? { api.map { "piRemoteNotices.\($0.scope)" } }

    func use(_ push: PiRemotePush) {
        self.push = push
        followNotices()
    }

    /// Only the signed-in account may notify: another one's address is given up.
    private func followNotices() {
        if wantsNotices { push?.register() } else { push?.unregister() }
    }

    func setNotices(_ on: Bool) async {
        guard let push, let api, let key = noticesKey else { return }
        let current = revision
        noticesProblem = nil
        if on {
            let allowed = await push.authorize()
            guard current == revision else { return }
            guard allowed else {
                noticesProblem = .denied
                return
            }
        }
        wantsNotices = on
        defaults.set(on, forKey: key)
        followNotices()
        guard !on else { return }
        pushToken = nil
        subscribed = []
        // The address is dead already; this only tidies the server's list.
        for mac in macs {
            if let publicKey = mac.publicKey {
                try? await api.subscribe(host: mac.id, publicKey: publicKey, token: nil)
            }
        }
    }

    func receivedPushToken(_ data: Data) {
        guard wantsNotices else { return }
        let token = data.map { String(format: "%02x", $0) }.joined()
        if token != pushToken { subscribed = [] }
        pushToken = token
        Task { await subscribe() }
    }

    func pushFailed() {
        if wantsNotices { noticesProblem = .failed }
    }

    /// Tells the server this phone's address for each Mac that does not have it.
    private func subscribe() async {
        guard !subscribing, serverNotifies, enabled else { return }
        subscribing = true
        defer { subscribing = false }
        let current = revision
        while current == revision, wantsNotices, let api, let token = pushToken,
              let mac = macs.first(where: { !subscribed.contains($0.id) && registered($0) }),
              let publicKey = mac.publicKey {
            do {
                try await api.subscribe(host: mac.id, publicKey: publicKey, token: token)
                guard current == revision, token == pushToken else { continue }
                subscribed.insert(mac.id)
                noticesProblem = nil
            } catch {
                if current == revision { noticesProblem = .failed }
                return
            }
        }
    }

    /// Whether the notice is about the session on screen.
    func shows(_ notice: PiRemoteNotice) -> Bool {
        guard presented, case .mac(notice.host)? = path.first, case .session(let id)? = path.last else { return false }
        return notice.names(id)
    }

    func open(_ notice: PiRemoteNotice) {
        guard macs.contains(where: { $0.id == notice.host }), !shows(notice) else { return }
        wanted = notice
        presented = true
        openWanted()
        guard wanted != nil else { return }
        // The list may be older than the session.
        path = [.mac(notice.host)]
        if let connection, connection.mac.id == notice.host { Task { await connection.refreshSessions() } }
    }

    /// Called again whenever the Mac's list of sessions changes.
    func openWanted() {
        guard let notice = wanted, connection?.mac.id == notice.host,
              let session = connection?.sessions?.first(where: { notice.names($0.id) }) else { return }
        wanted = nil
        path = [.mac(notice.host), .session(session.id)]
    }

    // MARK: - The open Mac

    private static let openKey = "piRemoteOpensWithoutOwner"

    /// Only the owner can turn the question off.
    func setAsksOwner(_ asks: Bool) async {
        guard signedIn, asks != asksOwner else { return }
        let current = revision
        if !asks {
            guard (try? await verifier.verify(fresh: true)) != nil, current == revision else { return }
        }
        defaults.set(!asks, forKey: Self.openKey)
        asksOwner = asks
    }

    private var entryKey: String? { api.map { "piRemoteEntry.\($0.scope)" } }

    private var choicesKey: String? { api.map { "workspace.choices.\($0.scope)" } }

    private var entered: Bool {
        guard let entryKey, let data = defaults.data(forKey: entryKey),
              let entry = try? JSONDecoder().decode(PiRemoteEntry.self, from: data) else { return false }
        return entry.opens(at: moment())
    }

    /// Asks for the owner once in 8 hours, unless the owner turned that off. Tools on a Mac may run without another question.
    func unlock() async {
        guard presented, signedIn, !unlocked, !inBackground else { return }
        let current = revision
        lockProblem = nil
        if !asksOwner || entered {
            unlocked = true
            return follow()
        }
        do {
            _ = try await verifier.verify()
        } catch PiRemoteVerifier.Failure.noPasscode {
            if current == revision { lockProblem = PiRemoteVerifier.needsPasscode }
            return
        } catch { return }
        guard current == revision, presented, !inBackground else { return }
        if let entryKey { defaults.set(try? JSONEncoder().encode(PiRemoteEntry(at: moment())), forKey: entryKey) }
        unlocked = true
        follow()
    }

    /// Keep a single transport per Mac. The overview shows session summaries
    /// from every registered computer without opening any of the conversations.
    func follow() {
        if let wanted, !presented || path != [.mac(wanted.host)] { self.wanted = nil }
        guard presented else {
            unlocked = false
            closeAll()
            return
        }
        guard unlocked, !inBackground, let api else { return }
        let visible = macs.filter { (hosts == nil || enabled) && registered($0) }
        for (id, current) in connections where !visible.contains(current.mac) {
            disconnect(id)
            drafts[id] = nil
            imageDrafts[id] = nil
        }
        for mac in visible {
            if connections[mac.id] == nil {
                let next = PiRemoteConnection(mac: mac, api: api, timing: timing, attempts: attempts, connect: connect)
                next.drafts = drafts.removeValue(forKey: mac.id) ?? [:]
                next.images = imageDrafts.removeValue(forKey: mac.id) ?? [:]
                next.moved = { [weak self, weak next] from, to in
                    guard let self, let next, connection === next, path.last == .session(from) else { return }
                    path[path.count - 1] = .session(to)
                }
                connections[mac.id] = next
            }
            connections[mac.id]?.start()
        }
        let selected: PiRemoteConnection?
        if case .mac(let id)? = path.first { selected = connections[id] } else { selected = nil }
        if connection !== selected {
            connection?.leave()
            connection = selected
        }
        if case .session(let session)? = path.last { connection?.open(session) } else { connection?.leave() }
        openWanted()
    }

    private func disconnect(_ id: String) {
        guard let current = connections.removeValue(forKey: id) else { return }
        if connection === current { connection = nil }
        let unsent = current.unsent
        if !unsent.isEmpty { drafts[id] = unsent }
        let photos = current.images.filter { !$0.value.isEmpty }
        if !photos.isEmpty { imageDrafts[id] = photos }
        current.end()
    }

    private func closeAll() {
        for id in Array(connections.keys) { disconnect(id) }
    }

    func enteredBackground() {
        inBackground = true
        verifier.enteredBackground()
        for current in connections.values { current.pause() }
    }

    func enteredForeground() {
        inBackground = false
        if verifier.enteredForeground(), asksOwner, !entered { unlocked = false }
        if unlocked { follow() }
    }
}
