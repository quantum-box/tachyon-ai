#if SWIFT_PACKAGE
import Foundation
import Observation
import Security

/// One private file per account and tenant. The server learns the display
/// label and the owner's brief. The local path and proposal stay here.
struct BotMacRegistration: Codable, Identifiable {
    let id: String
    let bot: String
    let folder: BotWorkFolder
    let key: String
    var proposal: BotProposal?
    var applied: String?
}

struct BotMacStorage {
    let url: URL

    func load() throws -> [BotMacRegistration] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([BotMacRegistration].self, from: Data(contentsOf: url))
    }

    func save(_ items: [BotMacRegistration]) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard try dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw BotWorkError.dataStore
        }
        let bytes = try JSONEncoder().encode(items)
        let temporary = dir.appending(path: UUID().uuidString)
        let fd = open(temporary.path, O_CREAT | O_WRONLY | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw BotWorkError.dataStore }
        defer { close(fd); unlink(temporary.path) }
        try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: bytes)
        guard fsync(fd) == 0, rename(temporary.path, url.path) == 0 else { throw BotWorkError.dataStore }
    }
}

@MainActor @Observable
final class BotMacHost {
    typealias Send = (String, BotMacAction) async throws -> BotMacTarget?
    typealias Registered = (String, String) async -> Bool?
    typealias Propose = (BotMacBrief, BotFileSnapshot, String) async throws -> BotProposal

    private let storage: BotMacStorage
    private let send: Send
    private let registered: Registered
    private let propose: Propose
    private var records: [BotMacRegistration]
    private(set) var issues: [String: String] = [:]
    private var offline = Set<String>()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var work: Task<Void, Never>?
    private var running: (id: String, request: String)?
    private var reviewing: Set<String> = []
    private var polling = false
    private var active = true

    static func start(api: BotAPI) -> BotMacHost? {
        guard Settings.chatOnly, let scope = api.macScope else { return nil }
        let url = Settings.directory.appending(path: "BotMac", directoryHint: .isDirectory)
            .appending(path: scope.storageKey + ".json")
        guard let host = try? BotMacHost(storage: .init(url: url), send: { bot, change in
            try await api.manageMac(bot, change)
        }, registered: { bot, id in
            do {
                return try await api.macRequests(bot).contains { $0.id == id }
            } catch TachyonAPI.APIError.http(404, _, _) {
                // An older server might lack Mac support. Retire the key only
                // if the Bot itself has been shared or removed in this account.
                guard let list = try? await api.list() else { return nil }
                if list.bots.contains(where: { $0.id == bot && $0.canEdit && $0.visibility == "private" }) {
                    return nil
                }
                return false
            } catch {
                return nil
            }
        }) else { return nil }
        host.startPolling()
        return host
    }

    init(storage: BotMacStorage, send: @escaping Send,
         registered: @escaping Registered = { _, _ in nil },
         propose: @escaping Propose = BotMacPi.propose) throws {
        self.storage = storage
        self.send = send
        self.registered = registered
        self.propose = propose
        records = try storage.load()
    }

    func startPolling() {
        guard loop == nil, !records.isEmpty, active else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                await self?.poll()
                do { try await Task.sleep(for: .seconds(25)) } catch { return }
            }
        }
    }

    func stop() {
        active = false
        loop?.cancel()
        loop = nil
        work?.cancel()
        work = nil
        running = nil
        records.removeAll()
        issues.removeAll()
        offline.removeAll()
    }

    func location(_ id: String, bot: String) -> String? {
        records.first { $0.id == id && $0.bot == bot }?.folder.path
    }

    func proposal(_ target: BotMacTarget, bot: String) -> BotProposal? {
        guard target.state == .review, let item = records.first(where: { $0.id == target.id && $0.bot == bot }),
              item.applied == nil, let draft = item.proposal, draft.request == target.requestId,
              draft.before.file == target.fileName else { return nil }
        return draft
    }

    func hasProposal(bot: String) -> Bool {
        records.contains { $0.bot == bot && $0.proposal != nil && $0.applied == nil }
    }

    private func persist(_ record: BotMacRegistration) throws {
        guard active else { throw CancellationError() }
        var next = records.filter { $0.id != record.id }
        next.append(record)
        try storage.save(next)
        records = next
    }

    func forget(_ id: String) throws {
        guard active, records.contains(where: { $0.id == id }) else { return }
        if running?.id == id { work?.cancel() }
        let next = records.filter { $0.id != id }
        try storage.save(next)
        records = next
        issues[id] = nil
        offline.remove(id)
        if records.isEmpty { loop?.cancel(); loop = nil }
    }

    func register(bot: String, label: String, folder: BotWorkFolder) async throws -> BotMacTarget {
        guard active else { throw CancellationError() }
        try await BotMacPi.verify()
        var random = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
            throw BotWorkError.dataStore
        }
        let key = random.map { String(format: "%02x", $0) }.joined()
        guard active, let target = try await send(bot, .register(label, key: key)),
              target.label == label, target.state == .idle, active else { throw BotWorkError.lost }
        do {
            try persist(BotMacRegistration(id: target.id, bot: bot, folder: folder, key: key))
        } catch {
            _ = try? await send(bot, .unregister(target.id))
            throw BotWorkError.dataStore
        }
        startPolling()
        return target
    }

    /// Poll only while this dedicated app is signed into the registration's
    /// original account. One local model request runs at a time.
    func poll() async {
        guard active, !polling else { return }
        polling = true
        defer { polling = false }
        for id in records.map(\.id) {
            guard active, !Task.isCancelled else { return }
            guard let item = records.first(where: { $0.id == id }), !reviewing.contains(id) else { continue }
            do {
                guard let target = try await send(item.bot, .poll(item.id, key: item.key)), target.id == id else {
                    throw BotWorkError.lost
                }
                try Task.checkCancellation()
                guard active, !reviewing.contains(id),
                      var local = records.first(where: { $0.id == id }) else { continue }
                if offline.remove(id) != nil { issues[id] = nil }
                if running?.id == id {
                    if running?.request != target.requestId || !target.state.busy { work?.cancel() }
                    continue
                }
                if target.requestId != local.proposal?.request || !target.state.busy {
                    if local.proposal != nil || local.applied != nil {
                        local.proposal = nil
                        local.applied = nil
                        try persist(local)
                    }
                }
                guard let request = target.requestId else { continue }
                switch target.state {
                case .queued where running == nil:
                    try await begin(item, target: target, request: request)
                case .preparing where local.proposal?.request == request:
                    // The response to Ready may have been lost during shutdown.
                    _ = try await step(local, request, .ready)
                case .applying where local.applied == request:
                    // Acknowledge a saved file, never perform a second write.
                    _ = try await step(local, request, .done)
                case .preparing, .review:
                    // A missing draft after a restart is not permission to regenerate.
                    if local.proposal == nil { _ = try await step(local, request, .fail) }
                default:
                    break
                }
            } catch TachyonAPI.APIError.http(404, _, _) {
                let exists = await registered(item.bot, id)
                guard active, !Task.isCancelled else { return }
                if exists == false {
                    do { try forget(id) }
                    catch { issues[id] = BotWorkError.dataStore.localizedDescription }
                } else {
                    offline.insert(id)
                    issues[id] = "登録先を確認できません。登録一覧を更新してください。"
                }
            } catch is CancellationError {
                return
            } catch {
                if active {
                    offline.insert(id)
                    issues[id] = "Mac の接続を確認できません。次回の更新で再確認します。"
                }
            }
        }
    }

    private func step(_ item: BotMacRegistration, _ request: String, _ step: BotMacAction.Step) async throws -> BotMacTarget {
        guard active, let next = try await send(item.bot, .advance(item.id, key: item.key, request: request, progress: step)),
              active, next.id == item.id, next.requestId == request,
              records.contains(where: { $0.id == item.id }) else { throw BotWorkError.lost }
        return next
    }

    private func begin(_ item: BotMacRegistration, target: BotMacTarget, request: String) async throws {
        let taken = try await step(item, request, .begin)
        guard taken.state == .preparing, taken.fileName == target.fileName, taken.instruction == target.instruction,
              let file = taken.fileName, let text = taken.instruction else { throw BotWorkError.lost }
        issues[item.id] = nil
        running = (item.id, request)
        work = Task { [weak self] in
            guard let self else { return }
            defer { self.running = nil; self.work = nil }
            do {
                try Task.checkCancellation()
                let input = BotMacBrief(file: file, instruction: text)
                let snapshot = try item.folder.snapshot(file)
                let result = try await self.propose(input, snapshot, request)
                try Task.checkCancellation()
                guard self.active, self.records.contains(where: { $0.id == item.id }),
                      result.before == snapshot, result.request == request else { return }
                var staged = item
                staged.proposal = result
                staged.applied = nil
                try self.persist(staged)
                // The Mac cannot apply the local draft until Ready is accepted.
                _ = try? await self.step(item, request, .ready)
            } catch is CancellationError {
                return
            } catch {
                guard self.active, !Task.isCancelled else { return }
                self.offline.remove(item.id)
                self.issues[item.id] = (error as? BotWorkError)?.errorDescription ?? BotWorkError.generation.localizedDescription
                _ = try? await self.step(item, request, .fail)
            }
        }
    }

    /// The only entry point to an actual file write is the Mac review button.
    func decide(bot: String, target: BotMacTarget, apply: Bool) async throws {
        guard active, let draft = proposal(target, bot: bot),
              var item = records.first(where: { $0.id == target.id && $0.bot == bot }),
              reviewing.insert(target.id).inserted else { throw BotWorkError.lost }
        defer { reviewing.remove(target.id) }
        if apply {
            let receipt = try await step(item, draft.request, .apply)
            guard receipt.state == .applying, receipt.fileName == draft.before.file,
                  active, !Task.isCancelled else { throw BotWorkError.lost }
            do {
                try item.folder.apply(draft)
            } catch {
                _ = try? await step(item, draft.request, .fail)
                item.proposal = nil
                try? persist(item)
                throw error
            }
            item.applied = draft.request
            do {
                try persist(item)
                _ = try await step(item, draft.request, .done)
            } catch {
                // A failed acknowledgement is never a prompt to apply again.
                if let i = records.firstIndex(where: { $0.id == item.id }) { records[i] = item }
                throw BotWorkError.unconfirmed
            }
        } else {
            _ = try await step(item, draft.request, .discard)
        }
        item.proposal = nil
        item.applied = nil
        try persist(item)
        issues[item.id] = nil
    }

    /// Only an authoritative response for this Bot may retire a missing binding.
    func reconcile(bot: String, targets: [BotMacTarget]) throws {
        for entry in records where entry.bot == bot && !targets.contains(where: { $0.id == entry.id }) {
            try forget(entry.id)
        }
    }
}
#endif
