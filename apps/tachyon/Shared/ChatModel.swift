import Foundation

enum ChatSearch {
    static func snippet(_ text: String, matching term: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first { String($0).localizedStandardContains(term) }
            .map(String.init) ?? text
        guard let found = line.localizedStandardRange(of: term) else { return String(line.prefix(100)) }
        let start = line.index(found.lowerBound, offsetBy: -24, limitedBy: line.startIndex) ?? line.startIndex
        return (start == line.startIndex ? "" : "…") + String(line[start...].prefix(100))
    }
}

/// Give the reader a next step for common connection failures. Preserve
/// specific server messages such as a login or billing requirement.
enum ChatErrorMessage {
    static func describe(_ error: Error) -> String {
        guard let network = error as? URLError else { return error.localizedDescription }
        switch network.code {
        case .notConnectedToInternet, .dataNotAllowed:
            return "インターネット接続を確認してください。"
        case .networkConnectionLost:
            return "通信が途切れました。接続を確認してからもう一度お試しください。"
        case .timedOut:
            return "接続がタイムアウトしました。しばらくしてからもう一度お試しください。"
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return "サーバーに接続できません。しばらくしてからもう一度お試しください。"
        default:
            return error.localizedDescription
        }
    }
}

/// Only a local user row can have a delivery state. A successful HTTP response
/// ends the send, even if the answer then takes minutes or the stream breaks.
enum MessageDelivery: Equatable {
    case sending
    case failed(String)
    case unconfirmed(String)

    /// Retrying a turn the server might have received can run and bill it twice.
    static func failure(_ error: Error, detail: String, beforeRequest: Bool = false) -> Self {
        if beforeRequest || error is AuthService.AuthError { return .failed(detail) }
        if case TachyonAPI.APIError.http(let status, _, _) = error,
           [400, 401, 402, 403, 404, 409, 413, 422, 429].contains(status) {
            return .failed(detail)
        }
        if let network = error as? URLError,
           [.notConnectedToInternet, .dataNotAllowed, .cannotFindHost, .dnsLookupFailed,
            .cannotConnectToHost].contains(network.code) {
            return .failed(detail)
        }
        return .unconfirmed("すでに届いている可能性があります。履歴を確認してください。")
    }

    var canRetry: Bool {
        if case .failed = self { return true }
        return false
    }
}

struct ChatMessage: Identifiable {
    enum Role {
        case user
        case assistant
    }

    let id = UUID()
    let role: Role
    var text: String
    var delivery: MessageDelivery?
    /// An assistant reply as it arrived, before tool-call markup is hidden from `text`.
    var raw = ""
    /// A problem with the run is not part of the answer the user can copy.
    var failure: String?
    var stopped = false
    /// Answers the agent offered to a question it asked.
    var options: [String] = []
    /// Show links as plain text. Outside text could have had a Bot put a figure
    /// it read into an address, and opening that would send the figure away.
    var inertLinks = false
    /// Names of the files sent with a user message.
    var attachments: [String] = []
    /// The files themselves, for messages sent in this run of the app
    /// (history from the server has only the names).
    var files: [Attachment] = []
    /// Files another client (Field) stored and listed with the message; by position
    /// in `attachments`, like `files`.
    var sharedFiles: [SharedFile] = []
    /// What this reply made or changed: the last version of each artifact.
    var artifacts: [ArtifactReference] = []
    /// Pages of connected services, shown with the reply.
    var apps: [McpAppView] = []
    /// What an assistant reply used, summed over its model round trips.
    var usage: TokenUsage?
    /// Recorded for a live reply. History may not include which model ran.
    var modelName: String?
}

/// Builds the on-screen messages from agent events, the same way for a live turn
/// and for a conversation replayed from history.
struct Transcript {
    private(set) var messages: [ChatMessage] = []
    private(set) var artifacts = ArtifactLibrary()
    private var lastSource: AgentEvent.TextSource?
    /// Field lists every file of the conversation with each message; a file is shown
    /// only with the message that first listed it.
    private var listedFileIDs: Set<String> = []

    /// Tokens and cost of the whole conversation.
    var usage: TokenUsage? {
        messages.compactMap(\.usage).reduce(nil) { total, next in (total ?? TokenUsage()) + next }
    }

    mutating func appendUser(_ text: String, files: [Attachment]) {
        messages.append(ChatMessage(role: .user, text: text, attachments: files.map(\.filename), files: files))
        lastSource = nil
    }

    /// A retry reuses the bubble and its original attachments, even when the
    /// person has already started writing the next message.
    mutating func beginSend(_ text: String, files: [Attachment]) -> ChatMessage {
        appendUser(text, files: files)
        messages[messages.count - 1].delivery = .sending
        return messages[messages.count - 1]
    }

    mutating func retry(_ id: UUID) -> ChatMessage? {
        guard var user = takeRejected(id) else { return nil }
        // A later turn may already have succeeded. Append in actual send order.
        user.delivery = .sending
        messages.append(user)
        lastSource = nil
        return user
    }

    private mutating func takeRejected(_ id: UUID) -> ChatMessage? {
        guard let i = messages.lastIndex(where: { $0.id == id }),
              messages[i].delivery?.canRetry == true else { return nil }
        return messages.remove(at: i)
    }

    mutating func accept(_ id: UUID) {
        guard messages.last?.id == id, messages.last?.delivery == .sending else { return }
        messages[messages.count - 1].delivery = nil
    }

    mutating func failSend(_ id: UUID, error: Error, beforeRequest: Bool) {
        guard messages.last?.id == id, messages.last?.delivery == .sending else { return }
        messages[messages.count - 1].delivery = .failure(
            error, detail: ChatErrorMessage.describe(error), beforeRequest: beforeRequest)
    }

    /// A dropped POST may still have reached the server. Only accept a new
    /// turn following the same history. Replay its display events, never its
    /// live tool callbacks, and keep the local files and bubble identity.
    mutating func reconcileSend(_ id: UUID, with history: [AgentEvent]) {
        guard let user = messages.last, user.id == id, case .unconfirmed = user.delivery else { return }
        let prior = messages.dropLast().filter { $0.role == .user && $0.delivery == nil }
        var index = 0
        for (offset, event) in history.enumerated() {
            guard case .user(let raw) = event else { continue }
            let text = SharedSessionText.userMessage(raw).text
            if index < prior.count {
                guard prior[index].text == text else { return }
                index += 1
                continue
            }
            guard text == user.text else { return }
            messages[messages.count - 1].delivery = nil
            for part in history.dropFirst(offset + 1) {
                if case .user = part { break }
                apply(part)
            }
            return
        }
    }

    mutating func apply(_ event: AgentEvent) {
        switch event {
        case .user(let text):
            // Sessions are shared with Field, which writes its uploads into the text.
            let shown = SharedSessionText.userMessage(text)
            let new = shown.files.filter { listedFileIDs.insert($0.id).inserted }
            messages.append(ChatMessage(
                role: .user, text: shown.text, attachments: new.map(\.name), sharedFiles: new))
            lastSource = nil
        case .text(let text, let source):
            let index = replyIndex()
            // A different kind of chunk is a new paragraph, not a continuation.
            if let lastSource, lastSource != source, !messages[index].raw.isEmpty {
                messages[index].raw += "\n\n"
            }
            messages[index].raw += text
            messages[index].text = SharedSessionText.reply(messages[index].raw)
            lastSource = source
        case .options(let options):
            messages[replyIndex()].options = options
        case .usage(let usage):
            let index = replyIndex()
            messages[index].usage = (messages[index].usage ?? TokenUsage()) + usage
        case .failure(let message):
            let index = replyIndex()
            messages[index].failure = message.isEmpty ? "返答を取得できませんでした。" : message
            messages[index].options = []
        case .artifact(let name, _, let args):
            runArtifactTool(name, args: args)
        case .app(let view):
            messages[replyIndex()].apps.append(view)
        case .activity, .openPage, .readPage, .workspace:
            break
        }
    }

    /// The same for a live call and one replayed from history, so both give the same versions.
    @discardableResult
    mutating func runArtifactTool(_ name: String, args: [String: Any]) -> ArtifactLibrary.Outcome {
        let outcome = artifacts.run(name, args: args)
        if case .changed(let reference) = outcome {
            let index = replyIndex()
            messages[index].artifacts.removeAll { $0.artifactID == reference.artifactID }
            messages[index].artifacts.append(reference)
        }
        return outcome
    }

    /// Only offer to put a failed request back when all its files are still
    /// available locally. This is an edit, never an automatic resend.
    var recoverableRequest: ChatMessage? {
        if let last = messages.last, let delivery = last.delivery, delivery != .sending { return last }
        guard messages.last?.failure != nil, let user = messages.dropLast().last,
              user.role == .user, user.attachments.count == user.files.count,
              !user.text.isEmpty || !user.files.isEmpty else { return nil }
        return user
    }

    mutating func recoverRequest(from row: UUID?) -> ChatMessage? {
        if let id = row ?? messages.last?.id, let rejected = takeRejected(id) { return rejected }
        // Only the last row can offer a copy of a possibly accepted request.
        guard row == nil || row == messages.last?.id else { return nil }
        return recoverableRequest
    }

    /// Usage events and hidden tool markup can create an assistant message
    /// even when the connection ends without a visible answer.
    mutating func finishReply() {
        guard let last = messages.last, last.delivery == nil else { return }
        if last.role == .assistant {
            guard last.failure == nil, !last.stopped, last.options.isEmpty, last.artifacts.isEmpty, last.apps.isEmpty,
                  last.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        }
        apply(.failure("返答がありませんでした。もう一度お試しください。"))
    }

    /// A cancelled generation may not have emitted any text yet. Leave a
    /// visible end to the turn, without presenting a network error.
    mutating func markStopped(beforeRequest: Bool = false) {
        if messages.last?.delivery == .sending {
            messages[messages.count - 1].delivery = beforeRequest
                ? .failed("送信を中止しました。")
                : .unconfirmed("送信を中止しました。すでに届いている可能性があります。")
            return
        }
        let index = replyIndex()
        messages[index].stopped = true
        messages[index].options = []
    }

    mutating func noteModel(_ name: String) {
        guard messages.last?.role == .assistant, messages.last?.modelName == nil else { return }
        messages[messages.count - 1].modelName = name
    }

    /// Drop the bytes held for retry/repeat without rewriting sent history.
    mutating func removeProjectFiles(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        for index in messages.indices where !messages[index].files.isEmpty {
            messages[index].files.removeAll { $0.projectFileID.map(ids.contains) == true }
            if messages[index].delivery?.canRetry == true {
                messages[index].attachments = messages[index].files.map(\.filename)
            }
        }
    }

    /// Pair a specific reply with the request it answers, never with an
    /// unrelated later turn or the draft currently being edited.
    func request(for reply: UUID) -> ChatMessage? {
        guard let index = messages.firstIndex(where: { $0.id == reply && $0.role == .assistant }) else { return nil }
        return messages[..<index].last { $0.role == .user && $0.delivery == nil }
    }

    /// The reply being written: the last message, or a new one after a user message.
    private mutating func replyIndex() -> Int {
        if messages.last?.role != .assistant {
            messages.append(ChatMessage(role: .assistant, text: ""))
        }
        return messages.count - 1
    }
}

/// The chat window's state: the conversation list, the open conversation and the turn in flight.
@MainActor
final class ChatModel: ObservableObject {
    @Published private(set) var transcript = Transcript()
    @Published private(set) var sessions: [SessionSummary] = []
    @Published private(set) var isRefreshingSessions = false
    @Published private(set) var nextSessionOffset: Int?
    @Published private(set) var archivedSessionIDs = Set<String>()
    private let archiveScope: @MainActor () -> String?
    private var loadedArchiveScope: String?

    var visibleSessions: [SessionSummary] { sessions.filter { !archivedSessionIDs.contains($0.id) } }
    var archivedSessions: [SessionSummary] { sessions.filter { archivedSessionIDs.contains($0.id) } }

    /// Why the conversation list could not be loaded, if it could not.
    @Published private(set) var sessionsError: String?
    /// Why renaming or deleting a conversation failed, until the user dismisses it.
    @Published var sessionActionError: String?
    /// The open conversation; nil for a new chat that has not been sent yet.
    @Published private(set) var sessionID: String? {
        didSet { Preferences.lastSessionID = sessionID }
    }
    @Published private var drafts = ChatDrafts()

    var draft: String {
        get { drafts.current.text }
        set { drafts.current.text = newValue }
    }

    private(set) var attachments: [Attachment] {
        get { drafts.current.files }
        set { drafts.current.files = newValue }
    }

    var draftID: UUID { drafts.current.id }
    var hasCurrentDraft: Bool { drafts.current.hasInput }

    var unsentChats: [ChatDrafts.Unsent] {
        // A Bot can cover a new chat before it has a session ID. On
        // iPhone the compact history can also cover the chat by itself.
        #if os(macOS)
        guard bots.chat != nil else { return drafts.unsent }
        #endif
        return drafts.visibleUnsent(includeCurrent: sessionID == nil && messages.isEmpty,
                                    projectID: newChatProjectID)
    }

    func discardUnsent(_ id: UUID) {
        if id == draftID {
            guard sessionID == nil && messages.isEmpty else { return }
            attachmentError = nil
        }
        drafts.discardUnsent(id)
    }

    func hasDraft(for id: String) -> Bool {
        id == sessionID ? hasCurrentDraft : drafts.hasDraft(for: id)
    }

    @Published var attachmentError: String?
    @Published private(set) var isRunning = false
    @Published private(set) var isLoadingHistory = false
    @Published private(set) var historyError: String?
    /// What the agent is doing while no text is arriving.
    @Published private(set) var activity: String?

    /// Everything used through this app since the total was last reset.
    @Published private(set) var totalUsage = Preferences.totalUsage {
        didSet { Preferences.totalUsage = totalUsage }
    }

    func resetTotalUsage() {
        totalUsage = TokenUsage()
    }

    /// Tools the app runs itself, offered to the agent: the Mac's side pane. None on iOS.
    var clientTools: [[String: Any]] = []
    /// Shows a page the agent asked to open (live replies only, never history).
    var onOpenPage: ((URL) -> Void)?
    /// The open page's text for the agent, or why there is none (`isError`).
    /// May wait for the user to agree.
    var onReadPage: (() async -> (text: String, isError: Bool))?
    /// Asks the user whether the agent may write a file in the project's folder.
    /// Without it, writes are declined unless the project allows them.
    var onConfirmWrite: ((Project, WorkspaceTools.WriteRequest) async -> Bool)?
    /// Shows a new version of an artifact and returns the problems its page ran into.
    /// Without it, the agent is not offered artifacts (iOS).
    var onArtifact: ((Artifact, ArtifactReference) async -> [String])?

    static let artifactsFeature = "aip.artifacts"
    /// Off until the server says that this tenant has artifacts.
    @Published private(set) var artifactsEnabled = false

    func artifact(_ id: Artifact.ID) -> Artifact? { transcript.artifacts[id] }

    func libraryAPI() -> LibraryAPI { api.libraryAPI() }

    // MARK: - Projects

    #if os(iOS)
    private var projectScope: String?
    @Published private(set) var projects: [Project] = []
    @Published private(set) var projectError: String?

    func loadProjects() {
        projectScope = nil
        projects = []
        guard let scope = api.piRemoteAPI()?.scope else {
            projectError = "プロジェクトの保存には個人アカウントが必要です。"
            return
        }
        do {
            projects = try ProjectStore.read(scope: scope)
            projectScope = scope
            projectError = nil
        } catch {
            projectError = "この端末のプロジェクトを読み込めませんでした。"
        }
    }

    /// Only publish after the local, protected copy succeeds. Never replace
    /// an unreadable store with a fresh one, or save into another tenant.
    func updateProject(_ item: Project, deleting: Bool = false) throws {
        guard let projectScope, api.piRemoteAPI()?.scope == projectScope else { throw AuthService.AuthError.notLoggedIn }
        let old = project(item.id)?.documents ?? []
        var updated = projects
        if deleting { updated.removeAll { $0.id == item.id } }
        else if let index = updated.firstIndex(where: { $0.id == item.id }) { updated[index] = item }
        else { updated.append(item) }
        try ProjectStore.write(updated, scope: projectScope)
        projects = updated
        followDocuments(of: item, old: old, deleting: deleting)
    }
    #else
    @Published private(set) var projects = ProjectStore.load() {
        didSet { ProjectStore.save(projects) }
    }
    #endif

    private func followDocuments(of item: Project, old: [ProjectDocument], deleting: Bool) {
        let remaining = Set(deleting ? [] : item.documents.map(\.id))
        let removed = Set(old.map(\.id)).subtracting(remaining)
        drafts.removeProjectFiles(removed)
        transcript.removeProjectFiles(removed)
        if newChatProjectID == item.id, sessionID == nil {
            if deleting { newChatProjectID = nil }
            else if messages.isEmpty {
                let original = Set(old.map(\.id))
                attach(item.documents.filter { !original.contains($0.id) }.map(\.attachment))
            }
        }
    }

    /// The project a new chat will start in; the open conversation keeps its own.
    @Published private(set) var newChatProjectID: String?

    /// The open conversation's project, or the one a new chat starts in.
    var currentProject: Project? {
        let id = sessionID.map { id in sessions.first { $0.id == id }?.projectID } ?? newChatProjectID
        return id.flatMap(project)
    }

    func project(_ id: String) -> Project? {
        projects.first { $0.id == id }
    }

    #if os(macOS)
    func saveProject(_ project: Project) {
        let old = self.project(project.id)?.documents ?? []
        defer { followDocuments(of: project, old: old, deleting: false) }
        if let index = projects.firstIndex(where: { $0.id == project.id }) {
            projects[index] = project
        } else {
            projects.append(project)
        }
    }

    /// Forgets the project on this device. Its conversations stay on the server and
    /// show under the history again.
    func deleteProject(_ id: String) {
        guard let project = project(id) else { return }
        projects.removeAll { $0.id == id }
        followDocuments(of: project, old: project.documents, deleting: true)
    }
    #endif

    /// Picks the project for the chat that has not been sent yet. The files of the
    /// project before it make way for its own; files the person added stay.
    func setNewChatProject(_ id: String?) {
        guard sessionID == nil, !isRunning, id != newChatProjectID else { return }
        attachments.removeAll { $0.projectFileID != nil }
        newChatProjectID = id
        attach((currentProject?.documents ?? []).map(\.attachment))
    }

    // MARK: - Pins

    @Published private(set) var pinnedSessionIDs = Preferences.pinnedSessionIDs {
        didSet { Preferences.pinnedSessionIDs = pinnedSessionIDs }
    }

    func isPinned(_ id: String) -> Bool { pinnedSessionIDs.contains(id) }

    func togglePin(_ id: String) {
        if let index = pinnedSessionIDs.firstIndex(of: id) {
            pinnedSessionIDs.remove(at: index)
        } else {
            pinnedSessionIDs.insert(id, at: 0)
        }
    }

    @Published private(set) var models: [ModelInfo] = []
    /// The model new messages are sent to; nil until the default is known.
    @Published var selectedModel: String? = Preferences.chatModel {
        didSet { Preferences.chatModel = selectedModel }
    }
    @Published var effort: ReasoningEffort = Preferences.reasoningEffort {
        didSet { Preferences.reasoningEffort = effort }
    }

    /// The user's own choice of models to show; nil until they change the default.
    @Published private var enabledModels: Set<String>? = Preferences.enabledModels {
        didSet { Preferences.enabledModels = enabledModels }
    }

    /// The chat window's magnification; 1 is 100%.
    @Published private(set) var zoom = Zoom.clamped(Preferences.zoom) {
        didSet { Preferences.zoom = zoom }
    }

    func zoomIn() { zoom = Zoom.clamped(zoom + Zoom.step) }
    func zoomOut() { zoom = Zoom.clamped(zoom - Zoom.step) }
    func resetZoom() { zoom = 1 }

    /// The selected model's display name, for buttons and titles.
    var selectedModelName: String {
        guard let id = selectedModel else { return "モデル" }
        return models.first { $0.id == id }?.name ?? id
    }

    /// Whether the thinking-effort setting does anything for the selected model.
    var effortApplies: Bool {
        selectedModel.map(ReasoningEffort.isSupported) ?? false
    }

    var messages: [ChatMessage] { transcript.messages }

    var sending: Bool { messages.last?.delivery == .sending }

    var conversationTitle: String {
        if let sessionID, let session = sessions.first(where: { $0.id == sessionID }) {
            return session.displayTitle
        }
        return firstMessageTitle ?? "Tachyon AI"
    }

    /// Use a short local title while the server creates and names a chat.
    var firstMessageTitle: String? {
        guard let first = messages.first, first.role == .user else { return nil }
        return first.text.prefix(60).split(whereSeparator: \.isNewline).first.map(String.init)
    }

    private let api: TachyonAPI
    /// The pages shown in the open conversation.
    private(set) lazy var apps = McpApps { [weak self] app, body in
        guard let self, let sessionID else { throw CancellationError() }
        return try await api.operateApp(sessionID: sessionID, appID: app, body)
    } suggest: { [weak self] text in
        guard let self else { return }
        draft = draft.isEmpty ? text : draft + "\n" + text
    }
    @Published private(set) var bots: BotLibrary
    /// The configured default chat model, known once the model list has loaded.
    private var defaultModel: String?
    private(set) var turn: Task<Void, Never>?
    /// Client tool calls (page reads, workspace tools) the agent is waiting on; they end
    /// with the turn that asked for them.
    private var pageReads: [Task<Void, Never>] = []
    /// Bumped whenever the open conversation changes, so stale work stops touching it.
    private var generation = 0

    init(api: TachyonAPI, archiveScope: (@MainActor () -> String?)? = nil) {
        self.api = api
        self.archiveScope = archiveScope ?? { api.piRemoteAPI()?.scope }
        bots = BotLibrary(api: api.botAPI())
        loadArchive()
        #if os(iOS)
        loadProjects()
        #endif
    }

    var selection: ConversationSelection? {
        if let chat = bots.chat { return .bot(chat.bot.id) }
        return sessionID.map(ConversationSelection.agent)
    }

    func select(_ destination: ConversationSelection) {
        switch destination {
        case .bot(let id): bots.open(id)
        case .agent(let id): open(id)
        }
    }

    // MARK: - Shared files

    /// What a file Field stored turns into on screen.
    enum SharedFileContent {
        /// Downloaded, for an image or text tab.
        case file(Attachment)
        /// Anything else (a PDF, say): a short-lived link to show in a web tab.
        case link(URL)
    }

    /// Fetches a file another client stored, to show it beside the chat.
    func load(_ file: SharedFile) async throws -> SharedFileContent {
        let url = try await api.storedFileURL(key: file.id)
        let isText = file.contentType.hasPrefix("text/")
            || ["application/json", "application/xml"].contains(file.contentType)
        guard file.isImage || isText else { return .link(url) }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false else {
            throw TachyonAPI.APIError.badResponse
        }
        return .file(Attachment(filename: file.name, contentType: file.contentType, data: data))
    }

    // MARK: - Sending

    /// Files attached explicitly can be sent alone. Project context doesn't
    /// count as a request until the user adds something to the draft.
    var canSend: Bool {
        !isRunning && !isLoadingHistory && historyError == nil && drafts.current.hasInput
    }

    var canRestoreRequest: Bool {
        !isRunning && drafts.current.isEmpty && transcript.recoverableRequest != nil
    }

    func canRestoreRequest(from message: ChatMessage) -> Bool {
        if message.id == messages.last?.id { return canRestoreRequest }
        return message.delivery?.canRetry == true && !isRunning && drafts.current.isEmpty
    }

    func restoreRequest(from row: UUID? = nil) {
        guard !isRunning, drafts.current.isEmpty, let user = transcript.recoverRequest(from: row) else { return }
        drafts.current = ChatDrafts.Draft(text: user.text, files: user.files)
        attachmentError = nil
    }

    func retrySend(_ id: UUID) {
        guard !isRunning, !isLoadingHistory, historyError == nil,
              let user = transcript.retry(id) else { return }
        run(user)
    }

    func repeatRequest(for reply: UUID) {
        guard !isRunning, !isLoadingHistory, historyError == nil,
              let question = transcript.request(for: reply), question.files.count == question.attachments.count else { return }
        run(transcript.beginSend(question.text, files: question.files))
    }

    /// Sends the draft and its attachments, or a suggested answer on its own.
    func send(_ text: String? = nil) {
        guard text != nil || canSend else { return }
        var task = (text ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        // Attachments belong to the draft, not to a tapped suggestion or answer.
        let files = text == nil ? attachments : []
        if task.isEmpty, !files.isEmpty {
            // The API needs a task; files alone are a request to look at them.
            task = "添付したファイルを確認してください。"
        }
        guard !task.isEmpty, !isRunning, !isLoadingHistory, historyError == nil else { return }
        if text == nil {
            drafts.current = ChatDrafts.Draft()
            attachmentError = nil
        }
        let user = transcript.beginSend(task, files: files)
        run(user)
        if text == nil { Vocabulary.shared.learn(fromTyped: task) }
    }

    private func run(_ user: ChatMessage) {
        isRunning = true
        activity = nil
        let project = currentProject
        var tools = clientTools
        if project?.folderBookmark != nil {
            tools += WorkspaceTools.definitions
        }
        let offersArtifacts = artifactsEnabled && onArtifact != nil
        if offersArtifacts {
            tools += ArtifactTools.definitions
        }

        let generation = self.generation
        let selectedModel = self.selectedModel
        let replyModel = selectedModelName
        let effort = self.effort
        turn = Task {
            guard generation == self.generation, !Task.isCancelled else { return }
            do {
                let sessionID: String
                if let existing = self.sessionID {
                    sessionID = existing
                } else {
                    sessionID = try await api.createSession(projectID: project?.id)
                    guard generation == self.generation else { return }
                    sessions.removeAll { $0.id == sessionID }
                    sessions.insert(
                        SessionSummary(id: sessionID, name: firstMessageTitle, updatedAt: Date(), projectID: project?.id), at: 0)
                    self.sessionID = sessionID
                }
                let events = api.execute(
                    sessionID: sessionID, task: user.text, model: selectedModel, effort: effort,
                    attachments: user.files, clientTools: tools, instructions: project?.agentInstructions,
                    maximumOutputTokens: offersArtifacts ? ArtifactTools.maximumOutputTokens : nil
                ) { [self] in
                    guard generation == self.generation else { return }
                    transcript.accept(user.id)
                }
                for try await event in events {
                    guard generation == self.generation else { return }
                    if case .usage(let usage) = event {
                        // Only live replies count; a conversation reopened from history does not.
                        totalUsage = totalUsage + usage
                    }
                    if case .openPage(let url) = event {
                        onOpenPage?(url)
                    }
                    if case .readPage(let toolID) = event {
                        answerReadPage(sessionID: sessionID, toolID: toolID)
                    }
                    if case .workspace(let name, let toolID, let args) = event {
                        answerWorkspace(name, args: args, project: project, sessionID: sessionID, toolID: toolID)
                    }
                    if case .artifact(let name, let toolID, let args) = event {
                        answerArtifact(name, args: args, sessionID: sessionID, toolID: toolID)
                        continue
                    }
                    if case .activity(let description) = event {
                        activity = description
                    } else {
                        activity = nil
                        transcript.apply(event)
                        if selectedModel != nil { transcript.noteModel(replyModel) }
                    }
                }
            } catch {
                // stop() and changing conversations both invalidate this turn.
                guard generation == self.generation, !Task.isCancelled else { return }
                if sending {
                    transcript.failSend(user.id, error: error, beforeRequest: sessionID == nil)
                } else {
                    transcript.apply(.failure(ChatErrorMessage.describe(error)))
                }
            }
            guard generation == self.generation else { return }
            transcript.finishReply()
            isRunning = false
            activity = nil
            // The run is over (finished, failed or ended by the server): a prompt still
            // open would answer a run that is gone.
            cancelPageReads()
            if let sessionID, case .unconfirmed = messages.last?.delivery {
                let history = try? await api.history(sessionID: sessionID)
                guard generation == self.generation, !Task.isCancelled else { return }
                if let history { transcript.reconcileSend(user.id, with: history) }
            }
            // The server names a conversation after its first turn.
            if sessionID != nil { await refreshSessions() }
        }
    }

    /// Sends the open page (once the user agrees) to the agent, which waits for it.
    private func answerReadPage(sessionID: String, toolID: String) {
        let generation = self.generation
        pageReads.append(Task {
            let answer = await onReadPage?()
                ?? (text: "No browser pane is available in this app.", isError: true)
            // Stopped, or the conversation changed while the user was deciding: the run is gone.
            guard !Task.isCancelled, generation == self.generation else { return }
            do {
                try await api.submitToolResult(
                    sessionID: sessionID, toolID: toolID, result: answer.text, isError: answer.isError)
            } catch {
                guard generation == self.generation else { return }
                transcript.apply(.failure(ChatErrorMessage.describe(error)))
            }
        })
    }

    /// Runs a workspace tool in the project's folder and sends the result to the agent.
    private func answerWorkspace(
        _ name: String, args: [String: Any], project: Project?, sessionID: String, toolID: String
    ) {
        let generation = self.generation
        if name == WorkspaceTools.write {
            activity = "ファイルを書き込み中…"
        } else {
            activity = "フォルダを読み込み中…"
        }
        pageReads.append(Task {
            let answer: (text: String, isError: Bool)
            if let project, let root = project.resolveFolder() {
                answer = await WorkspaceTools.run(name, args: args, root: root) { [weak self] request in
                    // The current setting: "always allow" chosen earlier in this turn counts.
                    let current = self?.project(project.id) ?? project
                    if current.allowsWritesWithoutAsking { return true }
                    return await self?.onConfirmWrite?(project, request) ?? false
                }
            } else {
                answer = ("The project's folder is not available on this device.", true)
            }
            guard !Task.isCancelled, generation == self.generation else { return }
            do {
                try await api.submitToolResult(
                    sessionID: sessionID, toolID: toolID, result: answer.text, isError: answer.isError)
            } catch {
                guard generation == self.generation else { return }
                transcript.apply(.failure(ChatErrorMessage.describe(error)))
            }
        })
    }

    /// Runs an artifact tool at once, so versions follow the order of the calls, then shows
    /// the page and tells the agent how that went.
    private func answerArtifact(_ name: String, args: [String: Any], sessionID: String, toolID: String) {
        let generation = self.generation
        let outcome = transcript.runArtifactTool(name, args: args)
        activity = "画面を準備中…"
        pageReads.append(Task {
            let answer: (text: String, isError: Bool)
            switch outcome {
            case .changed(let reference):
                guard let artifact = transcript.artifacts[reference.artifactID] else { return }
                let problems = await onArtifact?(artifact, reference) ?? []
                answer = (ArtifactTools.result(reference, problems: problems), false)
            case .read(let text):
                answer = (text, false)
            case .failed(let reason):
                answer = (reason, true)
            }
            guard !Task.isCancelled, generation == self.generation else { return }
            do {
                try await api.submitToolResult(
                    sessionID: sessionID, toolID: toolID, result: answer.text, isError: answer.isError)
            } catch {
                guard generation == self.generation else { return }
                transcript.apply(.failure(ChatErrorMessage.describe(error)))
            }
        })
    }

    // MARK: - Attachments

    func attach(urls: [URL]) {
        add(urls.map { url in { try AttachmentLoader.load(url: url) } })
    }

    func attach(imageData: Data, name: String) {
        add([{ try AttachmentLoader.load(imageData: imageData, name: name) }])
    }

    func attach(_ files: [Attachment]) {
        add(files.map { file in { file } })
    }

    func removeAttachment(_ id: Attachment.ID) {
        attachments.removeAll { $0.id == id }
        attachmentError = nil
    }

    /// Adds what loads and fits; the first problem is reported, the rest still go in.
    private func add(_ loaders: [() throws -> Attachment]) {
        attachmentError = nil
        for load in loaders {
            do {
                let file = try load()
                let total = attachments.reduce(file.data.count) { $0 + $1.data.count }
                guard total <= AttachmentLoader.maximumTotalBytes else { throw AttachmentError.tooLarge }
                attachments.append(file)
            } catch {
                attachmentError = attachmentError ?? error.localizedDescription
            }
        }
    }

    /// Closing the connection is how a run is cancelled; there is no cancel endpoint.
    func stop() {
        guard isRunning else { return }
        // Ignore late chunks and cancellation errors from the old turn.
        generation += 1
        turn?.cancel()
        turn = nil
        cancelPageReads()
        transcript.markStopped(beforeRequest: sessionID == nil)
        isRunning = false
        activity = nil
    }

    /// Ends page reads still waiting on the user, which also closes their prompt.
    private func cancelPageReads() {
        pageReads.forEach { $0.cancel() }
        pageReads = []
    }

    // MARK: - Conversations

    // Only IDs are local. The titles and transcript always come from the current account.
    private func loadArchive() {
        loadedArchiveScope = archiveScope()
        let ids = loadedArchiveScope.flatMap { UserDefaults.standard.stringArray(forKey: "chat.archive.\($0)") }
        archivedSessionIDs = Set(ids ?? [])
    }

    func setArchived(_ archived: Bool, for id: String) {
        guard sessions.contains(where: { $0.id == id }), archived != archivedSessionIDs.contains(id),
              !archived || sessionID != id || !isRunning else { return }
        guard let scope = loadedArchiveScope, scope == archiveScope() else {
            sessionActionError = "アーカイブには個人アカウントでのログインが必要です。"
            return
        }
        if archived {
            archivedSessionIDs.insert(id)
            if sessionID == id { startNewChat(in: .some(nil)) }
        } else {
            archivedSessionIDs.remove(id)
        }
        UserDefaults.standard.set(archivedSessionIDs.sorted(), forKey: "chat.archive.\(scope)")
    }

    /// Reopens the conversation that was on screen when the app last quit.
    func restoreLastConversation() {
        guard bots.chat == nil, sessionID == nil, messages.isEmpty, let last = Preferences.lastSessionID,
              !archivedSessionIDs.contains(last) else { return }
        open(last)
    }

    /// A new chat, in `projectID` or, by default, in the open conversation's project.
    func startNewChat(in projectID: String?? = nil, resuming unsent: ChatDrafts.Unsent? = nil) {
        let project: String?
        if let unsent {
            if unsent.id == draftID {
                bots.close()
                return
            }
            guard drafts.unsent.contains(where: { $0.id == unsent.id }) else { return }
            // A project may have been removed since the draft was started.
            project = unsent.projectID.flatMap(self.project)?.id
        } else {
            project = projectID ?? currentProject?.id
        }
        bots.close()
        resetConversation()
        drafts.switchConversation(from: sessionID, projectID: newChatProjectID, to: nil, resuming: unsent?.id)
        sessionID = nil
        newChatProjectID = project
        if unsent == nil, let files = currentProject?.documents { attach(files.map(\.attachment)) }
    }

    /// The new account must not inherit draft text, files or a still-loading history.
    func resetForAccountChange() {
        #if os(macOS) && SWIFT_PACKAGE
        bots.macHost?.stop()
        #endif
        bots.close()
        bots = BotLibrary(api: api.botAPI())
        #if os(iOS)
        loadProjects()
        #endif
        resetConversation()
        refreshID += 1
        modelRefreshID += 1
        models = []
        defaultModel = nil
        artifactsEnabled = false
        isRefreshingSessions = false
        sessions = []
        nextSessionOffset = nil
        loadArchive()
        sessionsError = nil
        sessionActionError = nil
        drafts = ChatDrafts()
        sessionID = nil
        newChatProjectID = nil
    }

    func rename(_ id: String, to name: String) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let old = sessions[index].name
        sessions[index].name = name
        do {
            try await api.renameSession(id, to: name)
        } catch {
            if let index = sessions.firstIndex(where: { $0.id == id }) { sessions[index].name = old }
            sessionActionError = ChatErrorMessage.describe(error)
        }
    }

    /// Deletes a conversation on the server. The open one makes way for a new chat.
    func delete(_ id: String) async {
        do {
            try await api.deleteSession(id)
        } catch {
            sessionActionError = ChatErrorMessage.describe(error)
            return
        }
        if sessionID == id { startNewChat() }
        drafts.remove(id)
        setArchived(false, for: id)
        sessions.removeAll { $0.id == id }
        pinnedSessionIDs.removeAll { $0 == id }
    }

    func open(_ id: String) {
        bots.close()
        guard id != sessionID || historyError != nil else { return }
        resetConversation()
        drafts.switchConversation(from: sessionID, projectID: newChatProjectID, to: id)
        sessionID = id
        isLoadingHistory = true

        let generation = self.generation
        Task {
            do {
                let events = try await api.history(sessionID: id)
                guard generation == self.generation else { return }
                var loaded = Transcript()
                events.forEach { loaded.apply($0) }
                transcript = loaded
            } catch {
                guard generation == self.generation else { return }
                historyError = ChatErrorMessage.describe(error)
            }
            isLoadingHistory = false
        }
    }

    private var modelRefreshID = 0

    func refreshModels() async {
        modelRefreshID += 1
        let requestID = modelRefreshID
        // Kept as it was when the server cannot be reached.
        if let features = try? await api.enabledFeatures([Self.artifactsFeature]), requestID == modelRefreshID {
            artifactsEnabled = features.contains(Self.artifactsFeature)
        }
        guard let (models, defaultModel) = try? await api.listModels(),
              requestID == modelRefreshID else { return }
        self.models = models
        self.defaultModel = defaultModel
        reconcileSelection()
    }

    // MARK: - Enabled models

    /// Providers in the order the server lists them.
    var providers: [String] {
        var seen: [String] = []
        for info in models where !seen.contains(info.provider) {
            seen.append(info.provider)
        }
        return seen
    }

    /// The models offered in the chat's model menu.
    var visibleModels: [ModelInfo] {
        models.filter(isEnabled)
    }

    func isEnabled(_ info: ModelInfo) -> Bool {
        if let enabledModels { return enabledModels.contains(info.id) }
        return Self.isEnabledByDefault(info, among: models)
    }

    func setEnabled(_ enabled: Bool, for infos: [ModelInfo]) {
        // The first change turns the default into an explicit list.
        var current = enabledModels ?? Set(models.filter(isEnabled).map(\.id))
        for info in infos {
            if enabled {
                current.insert(info.id)
            } else {
                current.remove(info.id)
            }
        }
        enabledModels = current
        reconcileSelection()
    }

    func resetEnabledModels() {
        enabledModels = nil
        reconcileSelection()
    }

    /// The GPT-6 family only. If the tenant has none, the menu falls back to everything
    /// rather than being empty.
    private static func isEnabledByDefault(_ info: ModelInfo, among models: [ModelInfo]) -> Bool {
        !models.contains(where: isGPT6) || isGPT6(info)
    }

    private static func isGPT6(_ info: ModelInfo) -> Bool {
        info.provider == "openai" && info.id.contains("gpt-6")
    }

    /// The selected model has to be one the menu shows.
    private func reconcileSelection() {
        let visible = visibleModels
        guard !visible.contains(where: { $0.id == selectedModel }) else { return }
        selectedModel = visible.contains(where: { $0.id == defaultModel }) ? defaultModel : visible.first?.id
    }

    private var refreshID = 0

    func refreshSessions() async {
        await loadSessions(offset: 0)
    }

    func loadOlderSessions() async {
        guard !isRefreshingSessions, let offset = nextSessionOffset else { return }
        await loadSessions(offset: offset)
    }

    private func loadSessions(offset: Int) async {
        // A pull to refresh can overlap the automatic reload at the end of a turn.
        refreshID += 1
        let requestID = refreshID
        isRefreshingSessions = true
        defer {
            if requestID == refreshID { isRefreshingSessions = false }
        }
        let latest: [SessionSummary]
        do {
            latest = try await api.listSessions(offset: offset)
            guard requestID == refreshID else { return }
            sessionsError = nil
        } catch {
            guard requestID == refreshID, !Task.isCancelled else { return }
            sessionsError = ChatErrorMessage.describe(error)
            return
        }
        // Count only server rows. Offset pages can overlap when another chat is updated.
        nextSessionOffset = latest.count == TachyonAPI.sessionPageSize ? offset + latest.count : nil
        var keep = offset == 0 ? [] : sessions
        if offset == 0 {
            let listed = Set(latest.map(\.id))
            keep = sessions.filter { (sessionID == $0.id || hasDraft(for: $0.id)) && !listed.contains($0.id) }
        }
        var seen = Set(keep.map(\.id))
        sessions = keep + latest.filter { seen.insert($0.id).inserted }
    }

    private func resetConversation() {
        stop()
        // Moving away before a new session exists, or after a refusal,
        // must not discard the request or replace a later draft.
        for user in messages.reversed() where user.delivery?.canRetry == true {
            drafts.keepUnsent(user, projectID: currentProject?.id)
        }
        generation += 1
        turn = nil
        apps.clear()
        transcript = Transcript()
        isRunning = false
        isLoadingHistory = false
        historyError = nil
        attachmentError = nil
        activity = nil
    }
}
