import Combine
import SwiftUI

/// Passes on the changes of a model, except for the text of a running reply
/// while the list is covered. Each piece of a reply would draw the list again.
@MainActor
private final class HistoryFeed: ObservableObject {
    private var changes: AnyCancellable?

    func follow(_ model: ChatModel, paused: Bool) {
        let source: AnyPublisher<Void, Never> = paused
            ? Publishers.Merge3(model.$sessions.dropFirst().map { _ in }, model.$sessionID.dropFirst().map { _ in },
                                model.$archivedSessionIDs.dropFirst().map { _ in }).eraseToAnyPublisher()
            : model.objectWillChange.map { _ in }.eraseToAnyPublisher()
        changes = source.sink { [weak self] in self?.objectWillChange.send() }
        // Shows what changed before this subscription.
        objectWillChange.send()
    }
}

struct MobileHistory: View, Equatable {
    /// Followed through `feed`, not directly.
    let model: ChatModel
    /// A running conversation covers this list.
    let paused: Bool
    @StateObject private var feed = HistoryFeed()
    let api: TachyonAPI
    @Binding var projectID: String?
    let split: Bool
    let close: () -> Void
    let settings: () -> Void
    let open: (SessionSummary) -> Void
    let resume: (ChatDrafts.Unsent) -> Void
    let newChat: (String?) -> Void

    /// Kept by the owner, so a conversation opened from a search leads back to it.
    @Binding var query: String
    @Binding var showingArchive: Bool
    @FocusState private var searchFocused: Bool
    @State private var renaming: SessionSummary?
    @State private var newName = ""
    @State private var deleting: SessionSummary?
    @State private var discarding: ChatDrafts.Unsent?
    @State private var editing: Project?
    @State private var snippets: [String: String] = [:]
    @State private var searched: Set<String> = []
    @State private var searchTask: Task<Void, Never>?
    @State private var searchError: String?

    /// The owner is drawn again with each piece of a reply. Skip the list then.
    nonisolated static func == (a: Self, b: Self) -> Bool { a.paused && b.paused && a.model === b.model }

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var project: Project? { projectID.flatMap(model.project) }
    private var source: [SessionSummary] { showingArchive ? model.archivedSessions : model.visibleSessions }
    private var canLoadMore: Bool {
        model.nextSessionOffset != nil && (!showingArchive || source.count < model.archivedSessionIDs.count)
    }
    private var results: [SessionSummary] {
        source.filter { item in
            item.displayTitle.localizedStandardContains(term) || snippets[item.id] != nil ||
                item.projectID.flatMap(model.project)?.name.localizedStandardContains(term) == true
        }
    }

    var body: some View {
        HomeStack(showsTop: project != nil, back: { projectID = nil }) { history } top: {
            if let project {
                ProjectDetails(model: model, project: project, back: { projectID = nil },
                               edit: { editing = project }, newChat: { newChat(project.id) },
                               row: { session in row(session) })
            }
        }
        .fullScreenCover(item: $editing) { entry in
            ProjectEditor(model: model, project: entry) { saved in
                editing = nil
                projectID = saved?.id
            }
        }
        .alert("チャットの名前を変更", isPresented: presented($renaming), presenting: renaming) { item in
            TextField("チャットの名前", text: $newName)
            Button("保存") {
                let title = newName
                Task { await model.rename(item.id, to: title) }
            }.disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("キャンセル", role: .cancel) {}
        }
        .alert("「\(deleting?.displayTitle ?? "")」を削除しますか？", isPresented: presented($deleting), presenting: deleting) { item in
            Button("削除", role: .destructive) { Task { await model.delete(item.id) } }
            Button("キャンセル", role: .cancel) {}
        } message: { _ in Text("このチャットとメッセージがすべての端末から削除されます。元に戻せません。") }
        .alert("下書きを破棄しますか？", isPresented: presented($discarding), presenting: discarding) { chat in
            Button("破棄", role: .destructive) { model.discardUnsent(chat.id) }
            Button("キャンセル", role: .cancel) {}
        } message: { chat in Text("「\(chat.title)」の未送信の文章と添付を破棄します。元に戻せません。") }
        .alert("操作できませんでした", isPresented: Binding(
            get: { model.sessionActionError != nil }, set: { if !$0 { model.sessionActionError = nil } })) {
            Button("閉じる", role: .cancel) {}
        } message: { Text(model.sessionActionError ?? "") }
        .onChange(of: term) { resetSearch() }
        .onChange(of: showingArchive) { resetSearch() }
        .onChange(of: model.archivedSessionIDs) {
            searchFocused = false
            if showingArchive && model.archivedSessionIDs.isEmpty { query = "" }
            resetSearch()
        }
        .onDisappear { resetSearch(includeCurrent: false) }
        .onChange(of: paused, initial: true) { feed.follow(model, paused: paused) }
        .onChange(of: ObjectIdentifier(model)) { feed.follow(model, paused: paused) }
    }

    private func presented<T>(_ item: Binding<T?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    /// A conversation has no row of its own until the server lists it.
    private var unlisted: Bool {
        !split && !model.messages.isEmpty && !model.sessions.contains { $0.id == model.sessionID }
    }

    private func leaveArchive() {
        searchFocused = false
        query = ""
        showingArchive = false
    }

    private var history: some View {
        VStack(spacing: 0) {
            HomeHeader(title: showingArchive ? "アーカイブ済み" : term.isEmpty ? "チャット一覧" : "会話を検索") {
                if showingArchive {
                    HomeButton(title: "チャット一覧に戻る", symbol: "chevron.left", action: leaveArchive)
                } else if !term.isEmpty {
                    HomeButton(title: "検索を閉じる", symbol: "xmark") { searchFocused = false; query = "" }
                } else {
                    HomeButton(title: "設定", symbol: "gearshape", action: settings)
                }
            } trailing: {
                if term.isEmpty && !showingArchive {
                    HomeButton(title: "新規チャット", symbol: "square.and.pencil") { newChat(nil) }
                }
            }
            HomeSearch(placeholder: showingArchive ? "アーカイブを検索" : "会話を検索", query: $query, focus: $searchFocused)
                .onSubmit { searchFocused = false }
                .homeColumn().padding(.top, 20)
            ScrollViewReader { proxy in
                List {
                    Group {
                        if let error = model.sessionsError {
                            ChatLoadFailure(title: "履歴を更新できませんでした", detail: error) {
                                Task { await model.refreshSessions() }
                            }.padding(.vertical, 16)
                        }
                        if model.isRefreshingSessions { ProgressView().frame(maxWidth: .infinity).padding(.top, 12) }
                        if showingArchive {
                            Text("この端末でアーカイブしたチャットです。")
                                .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 16)
                            if term.isEmpty {
                                ForEach(source) { row($0) }
                                if source.isEmpty && !canLoadMore && !model.isRefreshingSessions && model.sessionsError == nil {
                                    Text("アーカイブしたチャットはありません。")
                                        .font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 24)
                                }
                            } else { matches }
                        } else {
                            if unlisted && term.isEmpty { current }
                            drafts
                            if term.isEmpty { archiveLink; projects; recent } else { matches }
                        }
                        if canLoadMore {
                            Button("さらに前のチャットを読み込む") { Task { await model.loadOlderSessions() } }
                                .frame(minHeight: 50).disabled(model.isRefreshingSessions)
                        }
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
                .id(showingArchive)
                .listStyle(.plain)
                .listRowSpacing(0)
                .scrollContentBackground(.hidden)
                .homeColumn()
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await model.refreshSessions() }
                // Show the row of the conversation the person comes back from.
                .onChange(of: model.sessionID, initial: true) {
                    if !split, let id = model.sessionID { proxy.scrollTo(id) }
                }
            }
        }
        .homeSwipeBack(enabled: showingArchive, leaveArchive)
    }

    private var current: some View {
        Button(action: close) {
            HStack(spacing: 14) {
                Image(systemName: "bubble.left.fill").font(.title3).foregroundStyle(.tint).frame(width: 26)
                Text(model.conversationTitle).font(.body.weight(.medium)).lineLimit(2)
                Spacer(minLength: 2)
                if model.isRunning { ProgressView().controlSize(.small).accessibilityLabel("生成中") }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 10)
        .accessibilityHint("開いているチャットに戻ります")
    }

    @ViewBuilder private var archiveLink: some View {
        if !model.archivedSessionIDs.isEmpty {
            Button { showingArchive = true } label: {
                HomeRow(symbol: "archivebox", title: "アーカイブ済み")
            }
            .buttonStyle(.plain)
            .padding(.top, 10)
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.subheadline.bold()).frame(minHeight: 44)
            .padding(.top, 17).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var drafts: some View {
        let filtered = model.unsentChats.filter { term.isEmpty || $0.title.localizedStandardContains(term) }
        if !filtered.isEmpty {
            heading("下書き（起動中のみ）")
            ForEach(filtered) { item in
                Button { resume(item) } label: {
                    HomeRow(symbol: "pencil", title: item.title,
                            detail: item.projectID.flatMap(model.project)?.name, chevron: false)
                }
                .buttonStyle(.plain)
                .contextMenu { discardButton(item) }
                .swipeActions(allowsFullSwipe: false) { discardButton(item) }
            }
        }
    }

    private func discardButton(_ item: ChatDrafts.Unsent) -> some View {
        Button("下書きを破棄", systemImage: "trash", role: .destructive) { discarding = item }
    }

    private var projects: some View {
        VStack(spacing: 2) {
            HStack {
                Text("プロジェクト").font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                HomeButton(title: "プロジェクトを作成", symbol: "plus", surrounded: false) {
                    editing = Project(name: "")
                }.disabled(model.projectError != nil)
            }.padding(.top, 17)
            if let error = model.projectError {
                Button { model.loadProjects() } label: {
                    Label(error, systemImage: "arrow.clockwise").font(.footnote).multilineTextAlignment(.leading)
                }.frame(minHeight: 44)
            }
            ForEach(model.projects) { item in
                Button { projectID = item.id } label: {
                    HStack(spacing: 14) {
                        ProjectMark(size: 40)
                        Text(item.name).font(.callout.weight(.semibold))
                        Spacer()
                        Text("\(model.visibleSessions.count { $0.projectID == item.id })件").foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                    }.frame(minHeight: 54).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private var recent: some View {
        let sections = ConversationSections(sessions: model.visibleSessions, pins: model.pinnedSessionIDs, projects: [], search: "")
        if !sections.pinned.isEmpty {
            heading("ピン留め")
            ForEach(sections.pinned) { row($0) }
        }
        let groups = Dictionary(grouping: sections.recent) { item in
            guard let date = item.updatedAt else { return 3 }
            if Calendar.current.isDateInToday(date) { return 0 }
            if Calendar.current.isDateInYesterday(date) { return 1 }
            let age = Calendar.current.dateComponents([.day], from: date, to: Date()).day ?? 7
            return age < 7 ? 2 : 3
        }
        ForEach(groups.keys.sorted(), id: \.self) { index in
            heading(["今日", "昨日", "過去7日間", "以前"][index])
            ForEach(groups[index] ?? []) { row($0) }
        }
        if source.isEmpty && !canLoadMore && !model.isRefreshingSessions && model.sessionsError == nil && model.archivedSessionIDs.isEmpty {
            Text("チャットを始めると、ここに履歴が表示されます。")
                .font(.subheadline).foregroundStyle(.secondary).padding(.top, 32)
        }
    }

    private func row(_ item: SessionSummary) -> some View {
        let pinned = model.isPinned(item.id)
        let searching = !term.isEmpty && project == nil
        return HStack(spacing: 4) {
            openButton(item, pinned: pinned, searching: searching)
            if showingArchive {
                Button("戻す") { model.setArchived(false, for: item.id) }
                    .font(.subheadline.weight(.medium))
                    .buttonStyle(.bordered)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel("履歴に戻す")
            }
        }
        .contextMenu {
            archiveButton(item)
            if !showingArchive {
                pinButton(item, pinned: pinned)
                renameButton(item)
                if let project = item.projectID.flatMap(model.project) {
                    Button("プロジェクトを開く", systemImage: "folder") { projectID = project.id }
                }
                deleteButton(item)
            }
        }
        .swipeActions(edge: .leading) {
            if !showingArchive { pinButton(item, pinned: pinned).tint(.blue) }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            archiveButton(item).tint(.indigo)
            if !showingArchive { deleteButton(item) }
        }
    }

    private func openButton(_ item: SessionSummary, pinned: Bool, searching: Bool) -> some View {
        Button { open(item) } label: {
            HStack(alignment: searching ? .top : .center, spacing: 14) {
                Image(systemName: showingArchive ? "archivebox" : pinned ? "pin" : "bubble.left")
                    .font(.title3).foregroundStyle(.primary.opacity(0.75)).frame(width: 26)
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text(item.displayTitle).lineLimit(2).font(.body.weight(searching ? .semibold : .regular))
                        Spacer(minLength: 2)
                        if model.isRunning && item.id == model.sessionID {
                            ProgressView().controlSize(.small).accessibilityLabel("生成中")
                        }
                        if model.hasDraft(for: item.id) { Text("下書き").foregroundStyle(.orange).font(.caption) }
                        if let date = item.updatedAt, searching || Calendar.current.isDateInToday(date) {
                            Text(Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened)
                                 : date.formatted(.dateTime.month().day()))
                                .foregroundStyle(.secondary).font(.caption)
                        }
                    }
                    if searching {
                        if let snippet = snippets[item.id] {
                            Text(snippet).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        }
                        if let project = item.projectID.flatMap(model.project) {
                            Text(project.name).font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 54)
            .padding(.vertical, searching ? 14 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func archiveButton(_ item: SessionSummary) -> some View {
        Button(showingArchive ? "履歴に戻す" : "アーカイブ", systemImage: showingArchive ? "tray.and.arrow.up" : "archivebox") {
            model.setArchived(!showingArchive, for: item.id)
        }.disabled(!showingArchive && model.sessionID == item.id && model.isRunning)
    }

    private func pinButton(_ item: SessionSummary, pinned: Bool) -> some View {
        Button(pinned ? "ピン留めを外す" : "ピン留め", systemImage: pinned ? "pin.slash" : "pin") {
            model.togglePin(item.id)
        }
    }

    private func renameButton(_ item: SessionSummary) -> some View {
        Button("名前を変更", systemImage: "pencil") {
            newName = item.name ?? ""
            renaming = item
        }
    }

    private func deleteButton(_ item: SessionSummary) -> some View {
        Button("削除", systemImage: "trash", role: .destructive) { deleting = item }
    }

    @ViewBuilder private var matches: some View {
        let items = results
        HStack {
            heading("検索結果")
            Spacer()
            Text("\(items.count)件").font(.subheadline).foregroundStyle(HomeStyle.muted).padding(.top, 17)
        }
        ForEach(items) { item in
            row(item)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(HomeStyle.line).frame(height: 1).padding(.leading, 40)
                }
        }
        if let searchError { Text(searchError).font(.footnote).foregroundStyle(.secondary) }
        if searchTask != nil { ProgressView("本文を検索中…").padding(.vertical, 16) }
        else if source.contains(where: { !searched.contains($0.id) }) {
            Button(searched.isEmpty ? "会話の本文も検索" : "さらに前の本文を検索", systemImage: "text.magnifyingglass",
                   action: searchMessages).frame(minHeight: 50)
        } else if items.isEmpty && !canLoadMore {
            ContentUnavailableView("一致するチャットはありません", systemImage: "magnifyingglass")
        }
    }

    private func resetSearch(includeCurrent: Bool = true) {
        searchTask?.cancel()
        searchTask = nil
        snippets = [:]
        searchError = nil
        searched = []
        if includeCurrent, !term.isEmpty, let id = model.sessionID, source.contains(where: { $0.id == id }),
           !model.isLoadingHistory, model.historyError == nil {
            snippets[id] = model.messages.reversed().first { $0.text.localizedStandardContains(term) }.map { snippet($0.text) }
            searched.insert(id)
        }
    }

    /// There is no server-side body search. Look through a bounded page only
    /// on request and retain just matching lines for the current search.
    private func searchMessages() {
        let batch = source.filter { !searched.contains($0.id) }.prefix(10)
        let account = model.bots
        searchTask = Task {
            defer { if !Task.isCancelled { searchTask = nil } }
            searchError = nil
            for session in batch {
                guard !Task.isCancelled, account === model.bots else { return }
                do {
                    let events = try await api.history(sessionID: session.id)
                    guard !Task.isCancelled, account === model.bots else { return }
                    var transcript = Transcript()
                    for event in events {
                        switch event {
                        case .user, .text: transcript.apply(event)
                        default: break
                        }
                    }
                    if let match = transcript.messages.reversed().first(where: { $0.text.localizedStandardContains(term) }) {
                        snippets[session.id] = snippet(match.text)
                    }
                    searched.insert(session.id)
                } catch {
                    if !Task.isCancelled { searchError = ChatErrorMessage.describe(error) }
                    return
                }
            }
        }
    }

    private func snippet(_ text: String) -> String {
        ChatSearch.snippet(text, matching: term)
    }
}
