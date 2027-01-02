import Foundation
import Observation

/// The two kinds of conversation have distinct endpoints and must never be
/// opened through each other's history, delete or submit operations.
enum ConversationSelection: Hashable {
    case agent(String)
    case bot(String)
}

enum BotSheet: Identifiable {
    case create
    case edit(BotInfo)
    var id: String {
        switch self {
        case .create: return "new"
        case .edit(let bot): return bot.id
        }
    }
}

@MainActor
@Observable
final class BotLibrary {
    let api: BotAPI
    let icons: BotIcons
    #if os(macOS) && SWIFT_PACKAGE
    let macHost: BotMacHost?
    #endif
    private(set) var items: [BotInfo] = []
    private(set) var unread: Set<String> = []
    private(set) var loaded = false
    private(set) var error: String?
    private(set) var chat: BotChat?
    var sheet: BotSheet?
    private var drafts: [String: String] = [:]
    private var failedSends: [String: [BotSubmission]] = [:]
    private var revision = 0
    // This library belongs to one sign-in and tenant. Keep only the last few
    // private conversations in memory, never a live chat, lease or paging cursor.
    @ObservationIgnored private var previews: [BotHistoryPreview] = []
    let now: () -> ContinuousClock.Instant

    init(api: BotAPI, now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.api = api
        icons = BotIcons(scope: api.macScope?.storageKey)
        self.now = now
        #if os(macOS) && SWIFT_PACKAGE
        macHost = BotMacHost.start(api: api)
        #endif
    }

    /// A late list must not undo a creation, deletion, or read receipt.
    func refresh() async {
        revision += 1
        let current = revision
        do {
            let list = try await api.list()
            guard current == revision else { return }
            error = nil
            items = list.bots
            unread = Set(list.unread ?? [])
            drafts = drafts.filter { entry in items.contains { $0.id == entry.key } }
            failedSends = failedSends.filter { entry in items.contains { $0.id == entry.key } }
            if let chat {
                if let updated = items.first(where: { $0.id == chat.bot.id }) {
                    chat.bot = updated
                } else {
                    close()
                    drafts[chat.bot.id] = nil
                    failedSends[chat.bot.id] = nil
                    error = "この Bot は削除されたか、共有が終了しました。"
                }
            }
            previews.removeAll { preview in
                preview.expires <= now() || !items.contains { $0.id == preview.id && $0.isPrivateOwner }
            }
        } catch {
            guard current == revision, !Task.isCancelled else { return }
            if Self.accessLost(error) {
                forgetPreviews()
                chat?.discardHistory(error)
            }
            self.error = Self.message(error)
        }
        loaded = true
    }

    func forgetPreviews() {
        previews.removeAll()
    }

    /// The phone's list can show only the same brief, private preview that
    /// the chat itself is allowed to show before a fresh history response.
    func previewLines(for bot: BotInfo) -> [BotLine] {
        guard bot.isPrivateOwner, api.canPreviewHistory(),
              items.contains(where: { $0.id == bot.id && $0.isPrivateOwner }),
              let preview = previews.first(where: { $0.id == bot.id && $0.expires > now() }) else { return [] }
        return preview.log.lines
    }

    func hasDraft(_ id: String) -> Bool { drafts[id] != nil || failedSends[id]?.isEmpty == false }

    /// Explicit searches use one recent page per private Bot. Reading the
    /// page here never opens the chat, acknowledges notices or saves the log.
    func searchRecentMessages(_ id: String, term: String) async throws -> [String] {
        func allowed() -> Bool {
            api.canPreviewHistory() && error == nil && chat == nil &&
                items.contains { $0.id == id && $0.isPrivateOwner }
        }
        guard !term.isEmpty, allowed() else { return [] }
        let page = try await api.history(id)
        try Task.checkCancellation()
        guard allowed(), !page.answering else { return [] }
        return BotLog(page.messages).lines.reversed().lazy
            .filter { $0.message.text.localizedStandardContains(term) }
            .prefix(3).map { ChatSearch.snippet($0.message.text, matching: term) }
    }

    func open(_ id: String) {
        guard id != chat?.bot.id, let bot = items.first(where: { $0.id == id }) else { return }
        close()
        previews.removeAll { $0.expires <= now() }
        if !previews.isEmpty && !api.canPreviewHistory() { forgetPreviews() }
        let preview = previews.first { $0.id == id }
        previews.removeAll { $0.id == id }
        chat = BotChat(bot: bot, library: self, draft: drafts.removeValue(forKey: id) ?? "",
                       preview: preview, failedSends: failedSends.removeValue(forKey: id) ?? [])
    }

    func close() {
        guard let chat else { return }
        if !chat.draft.isEmpty { drafts[chat.bot.id] = chat.draft }
        let remaining = chat.unresolvedSends
        failedSends[chat.bot.id] = remaining.isEmpty ? nil : remaining
        if let preview = chat.historyPreview {
            previews.append(preview)
            if previews.count > 3 { previews.removeFirst() }
        }
        chat.leave()
        self.chat = nil
    }

    func save(_ draft: BotDraft, editing id: String?) async throws {
        let saved = try await api.save(draft, editing: id)
        revision += 1
        items.removeAll { $0.id == saved.id }
        items.insert(saved, at: 0)
        previews.removeAll { $0.id == saved.id }
        loaded = true
        error = nil
        sheet = nil
        if chat?.bot.id == saved.id { chat?.bot = saved }
        #if os(macOS) && SWIFT_PACKAGE
        if saved.visibility != "private" { try? macHost?.reconcile(bot: saved.id, targets: []) }
        #endif
        if id == nil { open(saved.id) }
    }

    func delete(_ id: String) async throws {
        try await api.delete(id)
        #if os(macOS) && SWIFT_PACKAGE
        try? macHost?.reconcile(bot: id, targets: [])
        #endif
        revision += 1
        if chat?.bot.id == id { close() }
        previews.removeAll { $0.id == id }
        items.removeAll { $0.id == id }
        unread.remove(id)
        drafts[id] = nil
        failedSends[id] = nil
        sheet = nil
    }

    func didRead(_ id: String) {
        revision += 1
        unread.remove(id)
    }

    func didTalk(_ id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }), index > 0 else { return }
        revision += 1
        let bot = items.remove(at: index)
        items.insert(bot, at: 0)
    }

    static func accessLost(_ error: Error) -> Bool {
        if case TachyonAPI.APIError.http(let code, _, _) = error { return [401, 403, 404].contains(code) }
        return false
    }

    static func message(_ error: Error) -> String {
        if case TachyonAPI.APIError.http(let code, _, _) = error {
            switch code {
            case 401: return "ログインし直してください。"
            case 402: return "残高または支払い設定を確認してください。"
            case 403: return "このテナントでこの操作を行う権限がありません。"
            case 404: return "この Bot または機能は利用できません。"
            case 409: return "前のメッセージへの返答を待ってから送信してください。"
            case 429: return "利用上限に達しました。時間をおいてお試しください。"
            case 500...599: return "接続先で問題が発生しました。時間をおいてお試しください。"
            default: break
            }
        }
        if (error as? URLError)?.code == .timedOut {
            return "サーバーから応答がありません。もう一度お試しください。"
        }
        return error.localizedDescription
    }
}

struct BotHistoryPreview {
    let id: String
    let expires: ContinuousClock.Instant
    let log: BotLog

    init?(id: String, expires: ContinuousClock.Instant, log: BotLog) {
        guard !log.lines.isEmpty else { return nil }
        var recent = BotLog()
        var bytes = 0
        for var line in log.lines.suffix(60) {
            // Keep the visible reply only, excluding raw tool markup.
            line.message.raw = ""
            line.message.apps = []
            bytes += line.message.text.utf8.count + (line.message.failure?.utf8.count ?? 0)
            for option in line.message.options { bytes += option.utf8.count }
            guard bytes <= 512 * 1024 else { return nil }
            recent.lines.append(line)
        }
        self.id = id
        self.expires = expires
        self.log = recent
    }
}

struct BotLine: Identifiable {
    var message: ChatMessage
    var notice: BotNotice?
    var serverMessageID: String?
    var id: UUID { message.id }

    /// Tool boundaries can split a single reply. Notices always stand alone.
    func continuesReply(after previous: BotLine?) -> Bool {
        message.role == .assistant && notice == nil && message.failure == nil
            && previous?.message.role == .assistant && previous?.notice == nil
            && previous?.message.failure == nil && previous?.message.text.isEmpty == false
    }

    static func sameContent(_ lhs: Self, _ rhs: Self) -> Bool {
        let a = lhs.message
        let b = rhs.message
        return a.role == b.role && a.text == b.text && a.options == b.options && a.delivery == b.delivery
            && a.inertLinks == b.inertLinks && a.apps == b.apps
            && a.failure == b.failure && lhs.notice == rhs.notice && lhs.serverMessageID == rhs.serverMessageID
    }
}

/// The same reducer is used for both the stream and replay. A notice is
/// always a separate row, even if it follows an assistant's reply.
struct BotLog {
    var lines: [BotLine] = []
    private var continuing = false

    init(_ chunks: [BotChunk] = []) {
        for chunk in chunks { append(chunk) }
    }

    mutating func beginSend(_ message: ChatMessage) {
        var user = message
        user.delivery = .sending
        lines.append(BotLine(message: user))
        continuing = false
    }

    mutating func accept(_ id: UUID) {
        guard let index = lines.indices.last, lines[index].id == id else { return }
        lines[index].message.delivery = nil
    }

    /// A different or longer persisted answer must not redraw the whole
    /// transcript, including the user's just-sent bubble.
    mutating func preservePrefix(of previous: BotLog) {
        for i in lines.indices.prefix(previous.lines.count) {
            guard BotLine.sameContent(lines[i], previous.lines[i]) else { break }
            lines[i] = previous.lines[i]
        }
    }

    mutating func append(_ chunk: BotChunk) {
        switch chunk {
        case .user(let text, let id):
            lines.append(BotLine(message: ChatMessage(role: .user, text: text), serverMessageID: id))
        case .text(let text, let completion, let notice, let fieldRead):
            guard !text.isEmpty else { return }
            if continuing, notice == nil, let index = lines.indices.last {
                let previous = lines[index].message.raw
                if fieldRead { lines[index].message.inertLinks = true }
                if completion, previous.trimmingCharacters(in: .whitespacesAndNewlines)
                    == text.trimmingCharacters(in: .whitespacesAndNewlines) { return }
                lines[index].message.raw += text
                lines[index].message.text = SharedSessionText.reply(lines[index].message.raw)
            } else {
                lines.append(BotLine(message: ChatMessage(role: .assistant, text: SharedSessionText.reply(text), raw: text,
                                                          inertLinks: fieldRead),
                                     notice: notice))
            }
            continuing = notice == nil
            return
        case .question(let text, let options, let fieldRead):
            // A pressed option is sent as the person's own words, so one that may hold
            // a figure from Field is only shown.
            let shown = fieldRead && !options.isEmpty
                ? text + "\n\n" + options.map { "- " + $0 }.joined(separator: "\n") : text
            lines.append(BotLine(message: ChatMessage(role: .assistant, text: shown,
                                                      options: fieldRead ? [] : options, inertLinks: fieldRead)))
        case .app(let view):
            lines.append(BotLine(message: ChatMessage(role: .assistant, text: "", apps: [view])))
        case .error(let text):
            lines.append(BotLine(message: ChatMessage(role: .assistant, text: "", failure: text)))
        case .boundary, .done: break
        case .ignored: return
        }
        continuing = false
    }
}
