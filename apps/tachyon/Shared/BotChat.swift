import Foundation
import Observation

/// One person's chat with one Bot. Each selection gets a fresh instance.
/// Only the server owns the turn; cancelling the reader cannot stop the Bot.
@MainActor
@Observable
final class BotChat {
    var bot: BotInfo {
        didSet {
            if !bot.isPrivateOwner {
                previewExpiry = nil
                if !loaded { log = BotLog() }
            }
            if bot.canHaveFriends != oldValue.canHaveFriends {
                friends.invalidate()
                friends = BotFriends(bot: bot, api: api)
            }
        }
    }
    private(set) var friends: BotFriends
    private weak var library: BotLibrary?
    let api: BotAPI
    var draft: String
    var error: String?
    private(set) var triggers: BotTriggers?
    private(set) var triggerError: String?
    private(set) var earlier: [BotLine] = []
    private(set) var log = BotLog()
    private(set) var loaded = false
    private(set) var loadingEarlier = false
    private(set) var sending = false
    private(set) var answering = false
    private(set) var needsRefresh = false
    private(set) var changing = false
    private(set) var rating: String?
    private(set) var before: String?
    private var start: String?
    private var readingNotice = false
    private var historyRevision = 0
    private var triggerRevision = 0
    private var left = false
    @ObservationIgnored private(set) var stream: Task<Void, Never>?
    @ObservationIgnored private var previewExpiry: ContinuousClock.Instant?

    init(bot: BotInfo, library: BotLibrary, draft: String = "", preview: BotHistoryPreview? = nil) {
        self.bot = bot
        self.library = library
        self.api = library.api
        self.friends = BotFriends(bot: bot, api: library.api)
        self.draft = draft
        if let preview, bot.isPrivateOwner, preview.id == bot.id {
            log = preview.log
            previewExpiry = preview.expires
        }
    }

    var historyPreview: BotHistoryPreview? {
        guard let expiry = previewExpiry, let library, expiry > library.now(),
              bot.isPrivateOwner, !left, !sending, !answering, !needsRefresh,
              api.canPreviewHistory() else { return nil }
        return BotHistoryPreview(id: bot.id, expires: expiry, log: log)
    }

    var canWrite: Bool { loaded && !answering && !sending && !needsRefresh && !left }
    var canSend: Bool {
        canWrite && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !tooLong
    }
    var tooLong: Bool { draft.utf8.count > 64 * 1024 }
    var lastUnread: String? {
        guard loaded else { return nil }
        return (log.lines.last { $0.notice?.read == false } ?? earlier.last { $0.notice?.read == false })?.notice?.id
    }

    func leave() {
        left = true
        friends.invalidate()
        stream?.cancel()
        stream = nil
    }

    func refresh() async {
        guard !left, !sending else { return }
        async let activity: Void = readTriggers()
        await readHistory()
        await activity
    }

    private func readHistory() async {
        guard !left, !sending else { return }
        historyRevision += 1
        let revision = historyRevision
        let allowPreview = bot.isPrivateOwner && api.canPreviewHistory()
        do {
            let page = try await api.history(bot.id, from: start)
            guard !left, revision == historyRevision else { return }
            if start == nil, let cursor = page.start {
                start = cursor
                before = page.hasEarlier ? cursor : nil
            }
            let next = BotLog(page.messages)
            // Preserve row identities across periodic reads and over the handover
            // from a stream to the persisted reply.
            if !next.lines.elementsEqual(log.lines, by: BotLine.sameContent) {
                log = next
            }
            answering = page.answering
            previewExpiry = allowPreview && bot.isPrivateOwner && api.canPreviewHistory()
                ? library?.now().advanced(by: .seconds(60)) : nil
            loaded = true
            if needsRefresh { error = nil }
            needsRefresh = false
        } catch {
            guard !left, revision == historyRevision, !Task.isCancelled else { return }
            if !loaded || BotLibrary.accessLost(error) { return discardHistory(error) }
            needsRefresh = true
            self.error = BotLibrary.message(error)
        }
    }

    func discardHistory(_ error: Error) {
        if BotLibrary.accessLost(error) { library?.forgetPreviews() }
        historyRevision += 1
        previewExpiry = nil
        stream?.cancel()
        sending = false
        answering = false
        earlier = []
        log = BotLog()
        start = nil
        before = nil
        loaded = false
        needsRefresh = true
        self.error = BotLibrary.message(error)
    }

    func readEarlier() async {
        guard let cursor = before, !loadingEarlier else { return }
        loadingEarlier = true
        defer { loadingEarlier = false }
        do {
            let page = try await api.history(bot.id, before: cursor)
            guard !left, before == cursor else { return }
            earlier.insert(contentsOf: BotLog(page.messages).lines, at: 0)
            before = page.hasEarlier && page.start != cursor ? page.start : nil
        } catch {
            guard !left, before == cursor, !Task.isCancelled else { return }
            if BotLibrary.accessLost(error) { return discardHistory(error) }
            self.error = BotLibrary.message(error)
        }
    }

    func send(_ choice: String? = nil) {
        let text = (choice ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard canWrite, !text.isEmpty, text.utf8.count <= 64 * 1024 else { return }
        historyRevision += 1
        previewExpiry = nil
        let oldCount = log.lines.count
        if choice == nil { draft = "" }
        error = nil
        sending = true
        log.append(.user(text))
        stream = Task {
            defer { stream = nil }
            var failure: Error?
            do {
                try await api.send(text, to: bot.id) { chunk in
                    guard !Task.isCancelled else { return }
                    if case .user = chunk { return } // Already shown above.
                    log.append(chunk)
                }
            } catch {
                failure = error
            }
            guard !left, !Task.isCancelled else { return }
            sending = false
            // Keep submission disabled until the server says the lease was released.
            answering = true
            if failure == nil { library?.didTalk(bot.id) }
            await refresh()
            guard !left, let failure else { return }
            let reached = !needsRefresh && log.lines.dropFirst(oldCount).contains {
                $0.message.role == .user && $0.message.text == text
            }
            if !reached {
                if choice == nil, draft.isEmpty { draft = text }
                error = BotLibrary.message(failure)
            }
        }
    }

    func readTriggers() async {
        guard !left, !changing else { return }
        triggerRevision += 1
        let revision = triggerRevision
        do {
            let found = try await api.triggers(bot.id)
            guard revision == triggerRevision else { return }
            triggers = found
            triggerError = nil
        } catch {
            guard revision == triggerRevision, !Task.isCancelled else { return }
            triggerError = BotLibrary.message(error)
        }
    }

    func change(_ change: BotChange) async throws {
        guard !left, !changing else { throw CancellationError() }
        changing = true
        triggerRevision += 1
        defer { changing = false }
        triggers = try await api.change(bot.id, change)
        triggerError = nil
    }

    /// Only the latest visible notice can advance the cursor. A newer notice
    /// arriving during this request must not be marked read.
    func markRead(through id: String) async {
        guard !left, !readingNotice, lastUnread == id else { return }
        readingNotice = true
        defer { readingNotice = false }
        do {
            try await api.markRead(bot.id, through: id)
            guard !left, lastUnread == id else { return }
            for i in log.lines.indices where log.lines[i].notice != nil { log.lines[i].notice?.read = true }
            for i in earlier.indices where earlier[i].notice != nil { earlier[i].notice?.read = true }
            library?.didRead(bot.id)
        } catch {
            // Leave it unread. The next foreground refresh can try again.
        }
    }

    func rate(_ notice: BotNotice, _ choice: String) async {
        guard loaded, !left, notice.rateable, rating == nil else { return }
        let value = choice == notice.rating ? nil : choice
        rating = notice.id
        defer { rating = nil }
        do {
            try await api.rate(bot.id, notice: notice.id, rating: value)
            if let i = log.lines.firstIndex(where: { $0.notice?.id == notice.id }) {
                log.lines[i].notice?.rating = value
            } else if let i = earlier.firstIndex(where: { $0.notice?.id == notice.id }) {
                earlier[i].notice?.rating = value
            }
        } catch {
            self.error = BotLibrary.message(error)
        }
    }
}
