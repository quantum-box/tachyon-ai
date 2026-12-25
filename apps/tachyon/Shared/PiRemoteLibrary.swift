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
    }

    private(set) var step = Step.connecting
    @ObservationIgnored private var task: Task<Void, Never>?

    init(_ link: PiRemoteLink, label: String, api: PiRemoteAPI, timing: PiRemoteTiming, connect: @escaping PiRemoteConnect,
         save: @escaping (PiRemoteMac) async throws -> Void) {
        task = Task { [weak self] in
            do {
                let own = Curve25519.KeyAgreement.PrivateKey()
                let ticket = try await api.ticket(host: link.host, publicKey: nil)
                try Task.checkCancellation()
                let wire = try await PiRemoteWire.open(
                    connect(ticket), .pairing(secret: link.secret), own: own, expecting: link.key,
                    introduction: JSONEncoder().encode(["label": Self.label(label)]), timing: timing)
                self?.step = .confirm(Self.digits(wire.hash))
                let name = try await Self.verdict(wire, timing)
                try Task.checkCancellation()
                let mac = PiRemoteMac(id: link.host, label: Self.label(name, fallback: "Mac"),
                                      macKey: link.key, privateKey: own.rawRepresentation)
                try await save(mac)
                self?.step = .done(mac)
            } catch {
                guard !Task.isCancelled else { return }
                self?.step = .failed(Self.text(error))
            }
        }
    }

    func cancel() { task?.cancel() }

    static func digits(_ hash: Data) -> String {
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

    private struct Refused: Error {}

    private static func verdict(_ wire: PiRemoteWire, _ timing: PiRemoteTiming) async throws -> String {
        let timer = Task {
            try await Task.sleep(for: timing.pairing)
            wire.close()
        }
        defer { timer.cancel() }
        do {
            try await wire.run(timing) { data in
                let verdict = try JSONDecoder().decode(Verdict.self, from: data)
                if ["paired", "refused"].contains(verdict.type) { throw verdict }
            }
        } catch let verdict as Verdict {
            guard verdict.type == "paired" else { throw Refused() }
            return verdict.label ?? ""
        }
        throw PiRemoteClosed()
    }

    private static func text(_ error: Error) -> String {
        switch error {
        case is Refused: return "Mac で登録が断られました。"
        case PiRemoteWire.Failure.wrongMac:
            return "QR コードを表示した Mac とは別の相手につながったため、中止しました。"
        case PiRemoteWire.Failure.handshake:
            return "この QR コードは使えません。Mac で新しいコードを表示して、もう一度読み取ってください。"
        case let closed as PiRemoteClosed where closed.status == 409 || closed.code == 4001:
            return "Mac につながりません。QR コードを表示したまま、もう一度お試しください。"
        case let closed as PiRemoteClosed where closed.status == 429:
            return "この Mac につないでいる端末が多すぎます。ほかの端末で画面を閉じてからお試しください。"
        case is PiRemoteClosed:
            return "登録が終わる前に接続が切れました。Mac で新しいコードを表示して、もう一度読み取ってください。"
        case is PiRemoteKeychain.Failure: return "この iPhone に登録を保存できませんでした。もう一度お試しください。"
        case TachyonAPI.APIError.http(404, _, _), TachyonAPI.APIError.http(403, _, _):
            return "この Mac は登録できません。Mac とこのアプリで、同じアカウントとテナントを使っているか確かめてください。"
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
        case session(String)
    }

    private(set) var macs: [PiRemoteMac] = []
    private(set) var enabled = false
    /// What the server lists. Nil until it answered.
    private(set) var hosts: [PiRemoteHost]?
    private(set) var error: String?
    private(set) var connection: PiRemoteConnection?
    private(set) var pairing: PiRemotePairing?

    var presented = false
    var path: [Route] = []

    let verifier: PiRemoteVerifier
    @ObservationIgnored private let makeAPI: () -> PiRemoteAPI?
    @ObservationIgnored private let vault: PiRemoteVault
    @ObservationIgnored private let timing: PiRemoteTiming
    @ObservationIgnored private let connect: PiRemoteConnect
    @ObservationIgnored private var api: PiRemoteAPI?
    @ObservationIgnored private var revision = 0

    init(vault: PiRemoteVault = PiRemoteKeychain(), verifier: PiRemoteVerifier? = nil, timing: PiRemoteTiming = .init(),
         connect: @escaping PiRemoteConnect = { PiRemoteWebSocket(ticket: $0) }, api: @escaping () -> PiRemoteAPI?) {
        self.vault = vault
        self.verifier = verifier ?? PiRemoteVerifier()
        self.timing = timing
        self.connect = connect
        makeAPI = api
        switchAccount()
    }

    /// Whether to offer the screens at all.
    var available: Bool { api != nil && (enabled || !macs.isEmpty || hosts?.isEmpty == false) }

    private var store: PiRemoteStore? { api.map { PiRemoteStore(vault: vault, scope: $0.scope) } }

    /// Drops everything of the account before, including open connections.
    func switchAccount() {
        revision += 1
        closeMac()
        cancelPairing()
        verifier.clear()
        presented = false
        path = []
        enabled = false
        hosts = nil
        error = nil
        macs = []
        api = makeAPI()
        load()
    }

    private func load() {
        do { macs = try store?.load() ?? [] } catch { self.error = "登録した Mac を読み出せませんでした。" }
    }

    func refresh() async {
        guard let api else { return }
        let current = revision
        do {
            let list = try await api.hosts()
            guard current == revision else { return }
            enabled = list.enabled
            hosts = list.hosts
            error = nil
        } catch {
            guard current == revision, !Task.isCancelled else { return }
            self.error = BotLibrary.message(error)
        }
    }

    func host(_ mac: PiRemoteMac) -> PiRemoteHost? { hosts?.first { $0.id == mac.id } }

    /// Whether the server still knows this phone. True until it says otherwise.
    func registered(_ mac: PiRemoteMac) -> Bool {
        hosts == nil || host(mac)?.clients.contains { $0.publicKey == mac.publicKey } == true
    }

    // MARK: - Adding and removing

    func pair(_ link: PiRemoteLink, label: String) {
        guard let api else { return }
        cancelPairing()
        let current = revision
        pairing = PiRemotePairing(link, label: label, api: api, timing: timing, connect: connect) { [weak self] mac in
            guard let self, current == revision, let store else { throw CancellationError() }
            let old = macs.first { $0.id == mac.id }
            do {
                try store.save(mac)
            } catch {
                try? await Self.unregister(mac, api)
                throw error
            }
            macs = try store.load()
            // A Mac holds only a few phones, so the key this one replaced must not stay.
            if let old { try? await Self.unregister(old, api) }
            await refresh()
        }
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
        if connection?.mac.id == mac.id { closeMac() }
        try store.remove(mac.id)
        macs = try store.load()
        await refresh()
    }

    private static func unregister(_ mac: PiRemoteMac, _ api: PiRemoteAPI) async throws {
        let host = try await api.hosts().hosts.first { $0.id == mac.id }
        guard let client = host?.clients.first(where: { $0.publicKey == mac.publicKey }) else { return }
        try await api.unpair(host: mac.id, client: client.id)
    }

    // MARK: - The open Mac

    /// Follows the screens: a Mac is connected only while one of its screens is open.
    func follow() {
        guard presented, case .mac(let id)? = path.first, let mac = macs.first(where: { $0.id == id }), let api else {
            return closeMac()
        }
        if connection?.mac != mac {
            closeMac()
            connection = PiRemoteConnection(mac: mac, api: api, timing: timing, connect: connect)
            connection?.start()
        }
        if case .session(let session)? = path.last { connection?.open(session) } else { connection?.leave() }
    }

    private func closeMac() {
        connection?.end()
        connection = nil
    }

    func enteredBackground() {
        verifier.enteredBackground()
        connection?.pause()
    }

    func enteredForeground() {
        verifier.enteredForeground()
        connection?.start()
    }
}
