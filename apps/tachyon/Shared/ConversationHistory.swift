import SwiftUI

extension SessionSummary {
    var displayTitle: String {
        guard let title = name?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            return "新規チャット"
        }
        return title
    }
}

/// Pinned rows retain the order chosen on this device. A conversation whose
/// project is absent on this device stays in the ordinary history.
struct ConversationSections {
    let pinned: [SessionSummary]
    let projects: [Project]
    let byProject: [String: [SessionSummary]]
    let recent: [SessionSummary]

    init(sessions: [SessionSummary], pins: [String], projects: [Project], search: String) {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = sessions.filter { query.isEmpty || $0.displayTitle.localizedStandardContains(query) }
        let byID = Dictionary(matches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        pinned = pins.compactMap { byID[$0] }

        let pinSet = Set(pins)
        let projectIDs = Set(projects.map(\.id))
        var groups: [String: [SessionSummary]] = [:]
        var recent: [SessionSummary] = []
        for session in matches where !pinSet.contains(session.id) {
            if let id = session.projectID, projectIDs.contains(id) {
                groups[id, default: []].append(session)
            } else {
                recent.append(session)
            }
        }
        self.recent = recent
        byProject = groups
        self.projects = projects.filter { query.isEmpty || groups[$0.id] != nil }
    }
}

struct ConversationHistory<ProjectHeader: View>: View {
    @ObservedObject var model: ChatModel
    var projects: [Project] = []
    let open: (ConversationSelection) -> Void
    let resume: (ChatDrafts.Unsent) -> Void
    /// Shows the person's Macs. Nil where they are not available.
    var openMacs: (() -> Void)?
    @ViewBuilder let projectHeader: (Project) -> ProjectHeader

    @State private var search = ""
    @State private var renaming: SessionSummary?
    @State private var newName = ""
    @State private var deleting: SessionSummary?
    @State private var discarding: ChatDrafts.Unsent?
    @State private var showsArchive = false

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let drafts = model.unsentChats
        let unsent = drafts.filter { query.isEmpty || $0.title.localizedStandardContains(query) }
        let sections = ConversationSections(
            sessions: model.visibleSessions, pins: model.pinnedSessionIDs, projects: projects, search: search)
        List(selection: Binding(
            get: { model.selection },
            set: { if let id = $0 { open(id) } }
        )) {
            if let openMacs, query.isEmpty {
                Section {
                    Button(action: openMacs) {
                        HStack {
                            Label("コンピュータ", systemImage: "laptopcomputer")
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("コンピュータで動いている pi を操作します")
                }
            }
            BotSidebar(library: model.bots, search: query)
            if !unsent.isEmpty {
                Section {
                    ForEach(unsent) { chat in
                        draftRow(chat)
                    }
                } header: {
                    Text("下書き（起動中のみ）").sidebarHeader()
                }
            }
            if !sections.pinned.isEmpty {
                Section {
                    rows(sections.pinned, pinned: true)
                } header: {
                    Text("ピン留め").sidebarHeader()
                }
            }
            ForEach(sections.projects) { project in
                Section {
                    rows(sections.byProject[project.id] ?? [])
                } header: {
                    projectHeader(project)
                }
            }
            if !sections.recent.isEmpty {
                Section {
                    rows(sections.recent)
                } header: {
                    Text("最近のチャット").sidebarHeader()
                }
            }
            let archived = model.archivedSessions.filter { query.isEmpty || $0.displayTitle.localizedStandardContains(query) }
            if !archived.isEmpty {
                // A search opens it, so that nothing found stays hidden.
                let shown = showsArchive || !query.isEmpty
                Section {
                    // A row, not a header: a sidebar keeps a section that was made
                    // without rows closed, and its own arrow only shows under the pointer.
                    Button { showsArchive.toggle() } label: {
                        HStack(spacing: 5) {
                            Text("アーカイブ済み").font(.subheadline.weight(.semibold))
                            Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                                .rotationEffect(.degrees(shown ? 90 : 0))
                                .accessibilityHidden(true)
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(Color.primary.opacity(0.66))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(!query.isEmpty)
                    .accessibilityValue(shown ? "開いています" : "閉じています")
                    if shown { rows(archived, archived: true) }
                }
            }
            if model.sessionsError != nil || (model.sessions.isEmpty && drafts.isEmpty && model.bots.items.isEmpty) {
                emptyState
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else if !query.isEmpty && archived.isEmpty && unsent.isEmpty && sections.recent.isEmpty && sections.pinned.isEmpty
                        && sections.projects.isEmpty && !model.bots.items.contains(where: { $0.name.localizedStandardContains(query) }) {
                VStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.title2)
                    Text("一致するチャットはありません")
                        .font(.callout)
                        .multilineTextAlignment(.center)
                    Button("検索をクリア") { search = "" }
                        .buttonStyle(.bordered)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
                .listRowBackground(Color.clear)
            }
        }
        #if os(iOS)
        .scrollContentBackground(.hidden)
        #endif
        #if os(macOS)
        .listStyle(.sidebar)
        .searchable(text: $search, placement: .sidebar, prompt: "チャット名・Bot 名を検索")
        .navigationSplitViewColumnWidth(min: 206, ideal: ChatLayout.sidebarWidth, max: 360)
        #else
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "チャット名・Bot 名を検索")
        .refreshable {
            await model.refreshSessions()
            await model.bots.refresh()
        }
        #endif
        .alert("チャット名を変更", isPresented: Binding(
            get: { renaming != nil }, set: { if !$0 { renaming = nil } }
        )) {
            TextField("チャット名", text: $newName)
            Button("変更") {
                if let session = renaming {
                    Task { await model.rename(session.id, to: newName) }
                }
                renaming = nil
            }
            .keyboardShortcut(.defaultAction)
            .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("キャンセル", role: .cancel) { renaming = nil }
        }
        .alert(
            "「\(deleting?.displayTitle ?? "")」を削除しますか？",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { session in
            Button("削除", role: .destructive) {
                Task { await model.delete(session.id) }
            }
            Button("キャンセル", role: .cancel) {}
        } message: { _ in
            Text("このチャットとメッセージがすべての端末から削除されます。元に戻せません。")
        }
        .alert(
            "下書きを破棄しますか？",
            isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }),
            presenting: discarding
        ) { chat in
            Button("破棄", role: .destructive) { model.discardUnsent(chat.id) }
            Button("キャンセル", role: .cancel) {}
        } message: { chat in
            Text("「\(chat.title)」の未送信の文章と添付を破棄します。元に戻せません。")
        }
        .alert(
            "操作できませんでした",
            isPresented: Binding(get: { model.sessionActionError != nil }, set: { if !$0 { model.sessionActionError = nil } }),
            presenting: model.sessionActionError
        ) { _ in
            Button("OK") { model.sessionActionError = nil }
        } message: { message in
            Text(message)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            if model.isRefreshingSessions {
                ProgressView("履歴を読み込み中…").controlSize(.small)
            } else if let error = model.sessionsError {
                ChatLoadFailure(
                    title: model.sessions.isEmpty ? "履歴を読み込めませんでした" : "履歴を更新できませんでした",
                    detail: error
                ) {
                    Task { await model.refreshSessions() }
                }
            } else {
                Image(systemName: "bubble.left.and.bubble.right").font(.title2)
                Text("チャットを始めると、ここに履歴が表示されます。")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
    }

    private func draftRow(_ chat: ChatDrafts.Unsent) -> some View {
        Button {
            resume(chat)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "pencil")
                    .foregroundStyle(.tint)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 3) {
                    Text(chat.title).lineLimit(2)
                    if let project = chat.projectID.flatMap(model.project) {
                        Text(project.name).zoomedFont(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: ChatLayout.target, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("未送信のチャットに戻ります。下書きはアプリの終了時に消えます。")
        .contextMenu { discardButton(chat) }
        #if os(iOS)
        .swipeActions(allowsFullSwipe: false) { discardButton(chat) }
        #endif
    }

    private func discardButton(_ chat: ChatDrafts.Unsent) -> some View {
        Button(role: .destructive) { discarding = chat } label: {
            Label("下書きを破棄", systemImage: "trash")
        }
    }

    private func rows(_ sessions: [SessionSummary], pinned: Bool = false, archived: Bool = false) -> some View {
        ForEach(sessions) { session in
            HStack(spacing: 9) {
                Image(systemName: pinned ? "pin.fill" : archived ? "archivebox" : "bubble.left")
                    .font(.callout)
                    .foregroundStyle(iconStyle(for: session, pinned: pinned))
                    .frame(width: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.displayTitle)
                        .lineLimit(2)
                    if model.hasDraft(for: session.id) {
                        Label("下書き", systemImage: "pencil")
                            .zoomedFont(.caption, weight: .medium)
                            .foregroundStyle(iconStyle(for: session, pinned: true))
                    } else if let date = session.updatedAt {
                        Text(date, format: .relative(presentation: .named))
                            .zoomedFont(.caption)
                            .foregroundStyle(.primary.opacity(0.65))
                    }
                }
            }
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .tag(ConversationSelection.agent(session.id))
            .contextMenu {
                if !archived { pinButton(session, pinned: pinned) }
                renameButton(session)
                Button(archived ? "履歴に戻す" : "アーカイブ", systemImage: archived ? "tray.and.arrow.up" : "archivebox") {
                    model.setArchived(!archived, for: session.id)
                }
                .disabled(!archived && model.sessionID == session.id && model.isRunning)
                Divider()
                deleteButton(session)
            }
            #if os(iOS)
            .swipeActions(edge: .leading) {
                pinButton(session, pinned: pinned).tint(.blue)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                deleteButton(session)
                renameButton(session).tint(.indigo)
            }
            #endif
        }
    }

    private func iconStyle(for session: SessionSummary, pinned: Bool) -> AnyShapeStyle {
        if model.selection == .agent(session.id) { return AnyShapeStyle(.primary) }
        return pinned ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)
    }

    private func pinButton(_ session: SessionSummary, pinned: Bool) -> some View {
        Button {
            model.togglePin(session.id)
        } label: {
            Label(pinned ? "ピン留めを外す" : "ピン留め", systemImage: pinned ? "pin.slash" : "pin")
        }
    }

    private func renameButton(_ session: SessionSummary) -> some View {
        Button {
            newName = session.name ?? ""
            renaming = session
        } label: {
            Label("名前を変更", systemImage: "pencil")
        }
    }

    private func deleteButton(_ session: SessionSummary) -> some View {
        Button(role: .destructive) { deleting = session } label: {
            Label("削除", systemImage: "trash")
        }
    }
}

private extension View {
    /// A Mac draws the headers of a sidebar itself.
    @ViewBuilder func sidebarHeader() -> some View {
        #if os(macOS)
        self
        #else
        foregroundStyle(Color.primary.opacity(0.66))
        #endif
    }
}
