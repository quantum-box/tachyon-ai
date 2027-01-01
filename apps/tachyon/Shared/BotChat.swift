import Foundation
import Observation

/// Keep only the local message and an anchor, never a second copy of the
/// transcript. Older servers omit message_id, so fall back to the user count.
struct BotSubmission: Identifiable {
    private(set) var user: ChatMessage
    private let previousID: String?
    private let priorUsers: Int
    var id: UUID { user.id }

    init(user: ChatMessage, after log: BotLog) {
        self.user = user
        self.user.delivery = nil
        let previous = log.lines.lazy.filter { $0.message.role == .user }
        previousID = previous.last?.serverMessageID
        priorUsers = previous.count
    }

    func interrupted(_ delivery: MessageDelivery = .unconfirmed("すでに届いている可能性があります。履歴を確認してください。")) -> Self {
        var copy = self
        copy.user.delivery = delivery
        return copy
    }

    /// Claim at most one new row. A 4xx refusal is final, so a similar
    /// question sent later must not be mistaken for this one.
    func reconcile(in log: inout BotLog, claimed: inout Set<Int>) -> Bool {
        guard user.delivery?.canRetry != true else { return false }
        let users = log.lines.indices.filter { log.lines[$0].message.role == .user }
        let first: Int
        if let previousID {
            guard let anchor = users.firstIndex(where: { log.lines[$0].serverMessageID == previousID }) else {
                return false
            }
            first = anchor + 1
        } else {
            first = priorUsers
        }
        guard let i = users.dropFirst(first).first(where: {
            !claimed.contains($0) && log.lines[$0].message.text == user.text
        }) else { return false }
        claimed.insert(i)
        log.lines[i].message = user
        log.lines[i].message.delivery = nil
        return true
    }
}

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
    let developments: BotDevelopments
    /// The pages shown in this chat.
    @ObservationIgnored private(set) lazy var apps = McpApps { [api, id = bot.id] app, body in
        try await api.operateApp(id, app: app, body)
    } suggest: { [weak self] text in
        guard let self else { return }
        draft = draft.isEmpty ? text : draft + "\n" + text
    }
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
    private(set) var failedSends: [BotSubmission]
    /// The stream can end before a new row is visible to the history reader.
    /// Only a *new* user row can confirm this send, even for repeated text.
    private var awaitingHistory: BotSubmission?
    private(set) var needsRefresh = false
    private(set) var changing = false
    private(set) var rating: String?
    private var proposedRating: String?
    private var ratingRevision = 0
    private(set) var before: String?
    private var start: String?
    private var readingNotice = false
    private var historyRevision = 0
    private var sendRevision = 0
    private var triggerRevision = 0
    private var left = false
    @ObservationIgnored private(set) var stream: Task<Void, Never>?
    @ObservationIgnored private var previewExpiry: ContinuousClock.Instant?

    init(bot: BotInfo, library: BotLibrary, draft: String = "", preview: BotHistoryPreview? = nil,
         failedSends: [BotSubmission] = []) {
        self.bot = bot
        self.library = library
        self.api = library.api
        self.friends = BotFriends(bot: bot, api: library.api)
        self.developments = BotDevelopments(api: library.api, botID: bot.id)
        self.draft = draft
        self.failedSends = failedSends
        if let preview, bot.isPrivateOwner, preview.id == bot.id {
            log = preview.log
            previewExpiry = preview.expires
        }
    }

    var historyPreview: BotHistoryPreview? {
        guard let expiry = previewExpiry, let library, expiry > library.now(),
              bot.isPrivateOwner, !left, !sending, !answering, !needsRefresh, awaitingHistory == nil,
              api.canPreviewHistory() else { return nil }
        return BotHistoryPreview(id: bot.id, expires: expiry, log: log)
    }

    var submitting: Bool { log.lines.last?.message.delivery == .sending }
    var unresolvedSends: [BotSubmission] {
        guard let pending = awaitingHistory, submitting || !sending else { return failedSends }
        return failedSends + [pending.interrupted()]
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
        apps.clear()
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
        let ratings = ratingRevision
        let allowPreview = bot.isPrivateOwner && api.canPreviewHistory()
        do {
            let page = try await api.history(bot.id, from: start)
            guard !left, revision == historyRevision else { return }
            if start == nil, let cursor = page.start {
                start = cursor
                before = page.hasEarlier ? cursor : nil
            }
            var next = BotLog(page.messages)
            if ratings != ratingRevision {
                // An older GET can finish after the rating PUT. Keep the
                // confirmed local rating until the next fresh read.
                for i in next.lines.indices {
                    if let id = next.lines[i].notice?.id,
                       let saved = log.lines.first(where: { $0.notice?.id == id })?.notice {
                        next.lines[i].notice?.rating = saved.rating
                    }
                }
            }
            var claimed = Set<Int>()
            if let pending = awaitingHistory {
                if pending.reconcile(in: &next, claimed: &claimed) {
                    library?.didTalk(bot.id)
                } else if page.answering {
                    // A disconnected stream may still be writing the turn.
                    // Do not roll it back, enable resend, or cache the partial log.
                    answering = true
                    needsRefresh = false
                    error = nil
                    return
                } else {
                    failedSends.append(pending.interrupted())
                }
                awaitingHistory = nil
            }
            if !failedSends.isEmpty {
                failedSends.removeAll { $0.reconcile(in: &next, claimed: &claimed) }
            }
            // Preserve row identities across periodic reads and over the handover
            // from a stream to the persisted reply.
            if !next.lines.elementsEqual(log.lines, by: BotLine.sameContent) {
                next.preservePrefix(of: log)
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
        apps.clear()
        stream?.cancel()
        awaitingHistory = nil
        if BotLibrary.accessLost(error) { failedSends = [] }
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
        if choice == nil { draft = "" }
        startSend(ChatMessage(role: .user, text: text), restoreDraft: choice == nil)
    }

    func retrySend(_ id: UUID) {
        guard canWrite, let i = failedSends.firstIndex(where: { $0.id == id }),
              failedSends[i].user.delivery?.canRetry == true else { return }
        startSend(failedSends.remove(at: i).user, restoreDraft: false)
    }

    func restoreSend(_ id: UUID) {
        guard canWrite, draft.isEmpty, let i = failedSends.firstIndex(where: { $0.id == id }) else { return }
        draft = failedSends.remove(at: i).user.text
    }

    private func startSend(_ user: ChatMessage, restoreDraft: Bool) {
        historyRevision += 1
        sendRevision += 1
        let revision = sendRevision
        previewExpiry = nil
        let submission = BotSubmission(user: user, after: log)
        awaitingHistory = submission
        error = nil
        sending = true
        log.beginSend(user)
        stream = Task {
            defer { if sendRevision == revision { stream = nil } }
            guard !left, !Task.isCancelled else { return }
            var failure: MessageDelivery?
            do {
                try await api.send(user.text, to: bot.id, accepted: {
                    guard !left, !Task.isCancelled else { return }
                    log.accept(user.id)
                    library?.didTalk(bot.id)
                }) { chunk in
                    guard !left, !Task.isCancelled else { return }
                    if case .user = chunk { return } // Already shown above.
                    log.append(chunk)
                }
            } catch {
                guard !left, !Task.isCancelled else { return }
                if BotLibrary.accessLost(error) {
                    if restoreDraft && draft.isEmpty { draft = user.text }
                    return discardHistory(error)
                }
                if submitting { failure = .failure(error, detail: BotLibrary.message(error)) }
            }
            guard !left, !Task.isCancelled else { return }
            sending = false
            // Keep submission disabled until the server says the lease was released.
            answering = true
            if case .failed(let reason) = failure {
                log.lines.removeLast()
                awaitingHistory = nil
                if restoreDraft && draft.isEmpty {
                    draft = user.text
                    error = reason
                } else {
                    failedSends.append(submission.interrupted(.failed(reason)))
                }
            } else if let failure, let i = log.lines.indices.last {
                log.lines[i].message.delivery = failure
            }
            await refresh()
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

    /// A pending vote is presentation-only. A failed PUT reveals the most
    /// recent server value and a pending vote never enters the history preview.
    func displayedRating(_ notice: BotNotice) -> String? {
        rating == notice.id ? proposedRating : notice.rating
    }

    func rate(_ notice: BotNotice, _ choice: String) async {
        guard loaded, !left, notice.rateable, rating == nil else { return }
        let value = choice == notice.rating ? nil : choice
        rating = notice.id
        proposedRating = value
        defer { rating = nil; proposedRating = nil }
        do {
            try await api.rate(bot.id, notice: notice.id, rating: value)
            guard loaded, !left else { return }
            ratingRevision += 1
            if let i = log.lines.firstIndex(where: { $0.notice?.id == notice.id }) {
                log.lines[i].notice?.rating = value
            } else if let i = earlier.firstIndex(where: { $0.notice?.id == notice.id }) {
                earlier[i].notice?.rating = value
            }
        } catch {
            guard loaded, !left else { return }
            self.error = BotLibrary.message(error)
        }
    }
}
