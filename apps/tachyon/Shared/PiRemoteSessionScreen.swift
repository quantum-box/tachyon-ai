import SwiftUI

/// One conversation with pi on the Mac.
struct PiRemoteSessionScreen: View {
    let library: PiRemoteLibrary
    let connection: PiRemoteConnection
    let dictation: Dictation?
    var reviewOnOpen = false
    @State private var reviewing: PiRemoteApproval?
    @FocusState private var focused: Bool
    @State private var sheet: Sheet?
    @Environment(\.dynamicTypeSize) private var typeSize

    private enum Sheet: Identifiable {
        case approval(PiRemoteApproval)
        case models, diff
        case text(String, [PiRemoteLine])

        var id: String {
            switch self {
            case .approval(let approval): "approval " + approval.id
            case .models: "models"
            case .diff: "diff"
            case .text: "text"
            }
        }
    }

    @State private var changes: WorkspaceDiff?
    @State private var apps: McpApps?
    @State private var removal = WorkspaceRemoval()
    private var session: PiRemoteSession? { connection.transcript?.session }
    /// The list hears of a pull request that was made after this opened.
    private var bot: PiRemoteSession.Bot? {
        session?.bot.map { opened in connection.sessions?.first { $0.id == id }?.bot ?? opened }
    }
    private var id: String { connection.openID ?? "" }
    private var running: Bool { session.map { $0.state != .idle } ?? false }

    var body: some View {
        Group {
            if let reviewing {
                PiRemoteApprovalScreen(connection: connection, verifier: library.verifier,
                                       approval: reviewing, returnToList: {
                    guard library.connection === connection, library.path.last == .session(id) else { return }
                    library.path = []
                })
            } else { conversation }
        }
        .onChange(of: session?.id, initial: true) {
            guard reviewOnOpen, let session, library.path.last == .session(session.id) else { return }
            reviewing = connection.transcript?.approvals.first
        }
    }

    private var conversation: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaBar(edge: .top, spacing: 0) { place.homeTitleBackdrop() }
            // What scrolled out of the box in the card counts as the bar, and would blur the conversation.
            .scrollEdgeEffectHidden(connection.transcript?.approvals.isEmpty == false, for: .bottom)
            .safeAreaBar(edge: .bottom, spacing: 0) { bottom }
            .onChange(of: session?.id) { changes = nil }
            .onChange(of: session?.id, initial: true) {
                apps?.clear()
                apps = session.map { session in
                    McpApps(operate: { [connection] in try await connection.app($0, in: session.id, $1) },
                            suggest: { [connection] in connection.suggest($0, in: session.id) })
                }
            }
            .onDisappear { apps?.clear() }
            .workspaceRemoval(removal)
            .task(id: [session?.id, session?.state.rawValue, connection.online ? "online" : nil,
                       connection.transcript?.items.last?.id]) {
                guard let session, connection.online else { return }
                if session.state == .running { try? await Task.sleep(for: .milliseconds(650)) }
                guard !Task.isCancelled else { return }
                if let result = try? await connection.diff(), !Task.isCancelled {
                    changes = WorkspaceDiff(result)
                }
            }
            .homeCover(item: $sheet) { sheet in
                switch sheet {
                case .approval(let approval):
                    PiRemoteApprovalScreen(connection: connection, verifier: library.verifier, approval: approval)
                case .models:
                    PiRemoteModelPicker(current: connection.transcript?.model, shelf: library.modelShelf, load: { try await connection.models() },
                                        note: { _ in session?.agent == nil ? "Antigravity のモデルは、新しいセッションで選べます。" : nil },
                                        choose: { try await connection.select($0) })
                case .diff: PiRemoteDiffScreen(connection: connection, changes: $changes)
                case .text(let title, let lines): PiRemoteTextScreen(title: title, lines: lines)
                }
            }
    }

    private var place: some View {
        HomeHeader(title: session.map { PiRemoteText.line($0.title) } ?? "セッション",
                   subtitle: session.map { PiRemoteText.line(connection.mac.label, limit: 15) + " · " + PiRemoteText.line($0.folderName) },
                   worktree: session?.worktree == true,
                   openSubtitle: { library.path.append(.computers) }, trailingButtons: 2) {
            HomeBack { library.path = [] }
        } trailing: {
            HomeButton(title: "変更を見る", symbol: "plus.forwardslash.minus") { sheet = .diff }
                .disabled(session == nil || !connection.online)
            SessionMenuButton {
                if let session {
                    // The list hears first of a terminal that opened the session.
                    let listed = connection.sessions?.first { $0.id == session.id }
                    MacSessionMenu(session: listed ?? session, connection: connection,
                                   archived: listed == nil && connection.archived?.contains { $0.id == session.id } == true,
                                   removal: removal) {
                        guard library.connection === connection, library.path.last == .session(session.id) else { return }
                        library.path = []
                    }
                }
            }
            .disabled(session == nil)
        }
    }

    @ViewBuilder private var content: some View {
        if let error = connection.openError, connection.transcript == nil {
            ScrollView {
                ChatLoadFailure(title: "会話を読み込めませんでした", detail: error, retry: connection.reopen).padding(24)
            }
        } else if let transcript = connection.transcript {
            let working = transcript.session.state == .running
            let rows = PiRemoteToolGroup.rows(transcript.items, working: working)
            TranscriptScrollView(sending: connection.sending[id] != nil) {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(rows) { row in
                        switch row {
                        case .item(let item): PiRemoteItemRow(item: item).equatable()
                        case .tools(let group):
                            PiRemoteToolGroupRow(group: group, folder: transcript.session.folder, online: connection.online) { title, lines in
                                sheet = .text(title, lines)
                            }
                            .equatable()
                            if let apps {
                                ForEach(group.apps) { McpAppRow(page: apps.page($0)) }
                            }
                        }
                    }
                    if let text = connection.sending[id] {
                        VStack(alignment: .trailing, spacing: 4) {
                            if let images = connection.sendingImages[id] {
                                PiRemoteImageRow(images: images.map(\.data)).opacity(0.6)
                            }
                            if !text.isEmpty { HomeBubble(text: text).opacity(0.6) }
                            Text("送信中…").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let text = connection.accepted[id] {
                        VStack(alignment: .trailing, spacing: 4) {
                            HomeBubble(text: text).opacity(0.6)
                            Text("受け付けました。コンピュータで順番が来ると始まります。").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    // The line of the tools says it where there is one.
                    if working && !rows.contains(where: \.live) {
                        Text("作業中…").font(.footnote).modifier(Shine(active: connection.online))
                    }
                }
                .frame(maxWidth: ChatLayout.columnWidth, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
            }
            .simultaneousGesture(TapGesture().onEnded { focused = false })
            .id(transcript.session.id)
            .environment(\.newestMcpApp, PiRemoteToolGroup.newestApp(transcript.items))
        } else if connection.online {
            ProgressView("会話を読み込んでいます…")
        } else {
            Color.clear
        }
    }

    private var bottom: some View {
        VStack(spacing: 0) {
            Group {
                if !connection.online { PiRemoteStatus(connection: connection) }
                if let notice = connection.notice {
                    ComposerNotice(text: notice) { connection.notice = nil }
                }
                if let error = connection.openError, connection.transcript != nil {
                    HStack {
                        Text(error).font(.footnote)
                        Spacer(minLength: 0)
                        Button("再読み込み", action: connection.reopen).buttonStyle(.bordered)
                    }
                }
                if let approval = connection.transcript?.approvals.first { card(approval) }
            }
            .frame(maxWidth: ChatLayout.columnWidth)
            .padding(.horizontal, ChatLayout.inset)
            if !focused, connection.online, let changes, !changes.files.isEmpty,
               connection.transcript?.approvals.isEmpty == true {
                DiffSummaryButton(changes: changes) { sheet = .diff }
            }
            if let bot { botNote(bot) }
            if session != nil, bot == nil || connection.workJob != nil { composer }
        }
        .padding(.top, 6)
    }

    private func card(_ approval: PiRemoteApproval) -> some View {
        PiRemoteApprovalCard(connection: connection, verifier: library.verifier, approval: approval, small: focused) {
            focused = false
            sheet = .approval(approval)
        }
        // What was seen of one request says nothing about the next.
        .id(approval)
    }

    private func botNote(_ bot: PiRemoteSession.Bot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack { botLabel; Spacer(); pullRequest(bot) }
                VStack(alignment: .leading, spacing: 4) { botLabel; pullRequest(bot) }
            }
            if connection.workJob == nil {
                Text("続きは Bot の会話から送れます。ここから送るには、コンピュータの pi-remote を 0.6.5 以降にしてください。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if running {
                Text("作業が終わると、続きを送れます。").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .homeColumn(inset: 20)
        .padding(.bottom, 4)
    }

    private var botLabel: some View {
        Label("Botの依頼", systemImage: "bubble.left.and.text.bubble.right")
            .font(.footnote.weight(.semibold)).foregroundStyle(.tint)
    }

    @ViewBuilder private func pullRequest(_ bot: PiRemoteSession.Bot) -> some View {
        if let link = bot.link {
            Link(destination: link) {
                Label("PR を開く", systemImage: "arrow.up.right.square").frame(minHeight: ChatLayout.target).contentShape(.rect)
            }
            .font(.footnote)
        }
    }

    private var composer: some View {
        let text = Binding(get: { connection.drafts[id] ?? "" }, set: { connection.drafts[id] = $0 })
        let images = Binding(get: { connection.images[id] ?? [] }, set: { connection.images[id] = $0.isEmpty ? nil : $0 })
        // The work of a Bot takes only text.
        let photos = bot == nil ? WorkPhotos(connection: connection) : .none
        let idle = (dictation?.phase ?? .idle) == .idle
        // A running turn of the worker takes no text, and no stop from here.
        let running = running && bot == nil
        let showAction = focused || HomeStyle.controlsStay || running || connection.canSend(id) || dictation == nil
        return VStack(alignment: .leading, spacing: 0) {
            if let dictation { HomeDictationStatus(dictation: dictation) }
            WorkImageStrip(images: images, photos: photos)
            HomeComposerRows(focused: focused, twoActions: showAction && dictation != nil) {
                TextField(bot == nil ? "追加の指示を入力" : "続きの指示を入力", text: text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...(focused || HomeStyle.controlsStay ? (typeSize.isAccessibilitySize ? 3 : 6) : 1))
                    .focused($focused)
                    .sendsOnReturn { if connection.canSend(id), idle { Task { await connection.send() } } }
            } controls: {
                WorkAttachMenu(text: text, images: images, photos: photos)
                if focused || HomeStyle.controlsStay, bot == nil {
                    Button { sheet = .models } label: {
                        let model = connection.transcript?.model
                        HomeChoice(title: model?.name?.mobileModelName ?? model?.id ?? "モデル")
                    }
                    .buttonStyle(.plain).disabled(running || !connection.online)
                    if let mode = connection.transcript?.mode {
                        PiRemoteModeMenu(mode: mode, modes: connection.modes) { choice in
                            Task { await connection.select(choice, verifier: library.verifier) }
                        }.disabled(!connection.online)
                    }
                }
                Spacer(minLength: 0)
                if let dictation { HomeMicrophone(dictation: dictation, text: text) { focused = false } }
                if running && !connection.canSend(id) {
                    PiRemoteRoundButton(symbol: "stop.fill", title: "作業を停止", color: HomeStyle.ink,
                                        enabled: connection.online && !connection.aborting) {
                        Task { await connection.abort() }
                    }
                } else if showAction {
                    PiRemoteRoundButton(symbol: "arrow.up", title: running ? "作業中の pi に送る" : "送信",
                                        color: HomeStyle.send, enabled: connection.canSend(id) && idle) {
                        focused = false
                        Task { await connection.send() }
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .contextMenu {
                        if running { Button("作業を停止", systemImage: "stop.fill") { Task { await connection.abort() } } }
                    }
                }
            }
        }
        .homeSurface().homeColumn(inset: 20).padding(.vertical, 6)
    }
}

// MARK: - Items

private struct PiRemoteItemRow: View, Equatable {
    let item: PiRemoteItem

    var body: some View {
        switch item.content {
        case .user(let text):
            if !item.images.isEmpty || item.imageCount > 0 {
                PiRemoteImageRow(images: item.images, count: item.imageCount)
            }
            if !text.isEmpty || (item.images.isEmpty && item.imageCount == 0) { HomeBubble(text: text) }
        case .assistant(let text, _):
            if !text.isEmpty {
                MarkdownView(text).equatable().lineSpacing(5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contextMenu {
                        Button("コピー", systemImage: "doc.on.doc") { CopyTextButton.copy(text) }
                    }
            }
        case .notice(let text, let error):
            Label {
                Text(MarkdownInline.linked(text)).textSelection(.enabled)
            } icon: {
                Image(systemName: error ? "exclamationmark.triangle.fill" : "info.circle")
                    .foregroundStyle(error ? .orange : .secondary)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        // Tools are shown by PiRemoteToolGroupRow.
        case .tool, .unknown: EmptyView()
        }
    }
}

/// Keep the transcript compact. Never reveal command arguments or output until requested.
private struct PiRemoteToolGroupRow: View, Equatable {
    let group: PiRemoteToolGroup
    let folder: String
    let online: Bool
    let showAll: (String, [PiRemoteLine]) -> Void
    @State private var expanded = false

    static func == (a: Self, b: Self) -> Bool { a.group == b.group && a.folder == b.folder && a.online == b.online }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 7) {
                    HStack(spacing: 7) {
                        Image(systemName: group.symbol).accessibilityHidden(true)
                        Text(group.compactTitle).lineLimit(1).truncationMode(.middle)
                    }
                    .modifier(Shine(active: group.live && online))
                    if let problem = group.problems {
                        Text(problem).foregroundStyle(.red).layoutPriority(1)
                    }
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: ChatLayout.target, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "開いています" : "閉じています")
            if expanded {
                ForEach(group.steps) { step in
                    PiRemoteToolRow(tool: step.tool, folder: folder, showAll: showAll)
                        .overlay(alignment: .leading) {
                            if step.id != group.steps.last?.id {
                                Rectangle().fill(.quaternary).frame(width: 1)
                                    .padding(.top, 35).padding(.leading, 11).allowsHitTesting(false)
                            }
                        }
                }
            }
        }
    }
}

private struct PiRemoteToolRow: View {
    let tool: PiRemoteItem.Tool
    let folder: String
    let showAll: (String, [PiRemoteLine]) -> Void
    @State private var open = false

    private static let preview = 24

    private var title: String {
        let running = tool.status == .running
        switch PiRemoteToolGroup.Kind(tool.name) {
        case .read: return running ? "ファイルを確認中" : "ファイルを確認"
        case .search: return running ? "検索中" : "検索"
        case .change: return running ? "ファイルを変更中" : "ファイルの変更"
        case .command: return running ? "コマンドを実行中" : "コマンドの実行"
        case .other: return PiRemoteText.line(tool.name, limit: 48)
        }
    }

    private var status: (label: String, symbol: String, tint: Color) {
        switch tool.status {
        case .done: ("完了", "checkmark", .green)
        case .running: ("実行中", "circle.fill", .blue)
        case .failed: ("失敗", "exclamationmark", .red)
        case .denied: ("拒否", "xmark", .red)
        }
    }

    private var step: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: status.symbol)
                .font(.system(size: tool.status == .running ? 9 : 12, weight: .bold))
                .foregroundStyle(status.tint).frame(width: 23, height: 23)
                .background(status.tint.opacity(0.13), in: Circle())
                .accessibilityLabel(status.label)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(title).font(.subheadline.weight(.semibold))
                        .foregroundStyle(tool.status == .running ? Color.blue : HomeStyle.ink)
                    if tool.status == .failed || tool.status == .denied {
                        Text(status.label).font(.footnote).foregroundStyle(.red)
                    }
                }
                Text(PiRemoteToolGroup.title(tool, folder: folder))
                    .font(.footnote.monospaced()).foregroundStyle(HomeStyle.muted)
                    .lineLimit(2).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                .rotationEffect(.degrees(open ? 90 : 0)).padding(.top, 5)
                .accessibilityHidden(true)
        }
        .multilineTextAlignment(.leading)
        .padding(.top, 9).padding(.bottom, 13).contentShape(Rectangle())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { open.toggle() } label: { step }
                .buttonStyle(.plain)
                .accessibilityValue(open ? "開いています" : "閉じています")
            if open {
                VStack(alignment: .leading, spacing: 10) {
                    // The line above is shortened; this is what really ran.
                    VStack(alignment: .leading, spacing: 2) {
                        Text(PiRemoteText.line(tool.name, limit: 40)).font(.caption).foregroundStyle(.secondary)
                        if !tool.title.isEmpty {
                            Text(PiRemoteText.visible(tool.title)).font(.footnote.monospaced()).textSelection(.enabled)
                        }
                    }
                    Divider()
                    if let diff = tool.diff { part("変更", PiRemoteLine.diff(diff)) }
                    if !tool.output.isEmpty { part("出力", PiRemoteLine.plain(tool.output)) }
                    if tool.diff == nil && tool.output.isEmpty {
                        Text(tool.status == .running ? "まだ出力はありません" : "出力はありません")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 12))
                .padding(.leading, 37).padding(.bottom, 12)
            }
        }
    }

    private func part(_ title: String, _ lines: [PiRemoteLine]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            PiRemoteLines(lines: Array(lines.prefix(Self.preview)), lineLimit: 6)
                // The text lines up with the command above; only the colours reach further out.
                .padding(.horizontal, -6)
            Button("\(title)をすべて見る（\(lines.count) 行）") { showAll(PiRemoteText.line(tool.title, limit: 60), lines) }
                .font(.footnote.weight(.medium))
                .frame(minHeight: 32)
        }
    }
}

/// Lines wrap instead of scrolling sideways, so nothing is out of sight.
struct PiRemoteLines: View {
    let lines: [PiRemoteLine]
    var lineLimit: Int?
    /// A few lines are laid out at once, so that their height is known.
    var few = false

    var body: some View {
        if few {
            VStack(alignment: .leading, spacing: 0) { rows }
        } else {
            LazyVStack(alignment: .leading, spacing: 0) { rows }
        }
    }

    private var rows: some View {
        ForEach(lines) { line in
            Text(line.text.isEmpty ? " " : line.text)
                .font(.footnote.monospaced().weight(line.kind == .header ? .semibold : .regular))
                .foregroundStyle(line.kind == .hunk ? .secondary : .primary)
                .lineLimit(lineLimit)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background { Rectangle().fill(color(line.kind)) }
        }
    }

    private func color(_ kind: PiRemoteLine.Kind) -> Color {
        switch kind {
        case .added: .green.opacity(0.18)
        case .removed: .red.opacity(0.18)
        default: .clear
        }
    }
}

private struct PiRemoteTextScreen: View {
    let title: String
    let lines: [PiRemoteLine]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView { PiRemoteLines(lines: lines).padding(12) }
                .navigationTitle(title)
                .inlineTitle()
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完了") { dismiss() } } }
        }
        .piRemotePrivate()
    }
}

// MARK: - Controls of the message field

struct PiRemoteModeMenu: View {
    let mode: PiRemoteMode
    let modes: [PiRemoteMode]
    let choose: (PiRemoteMode) -> Void

    var body: some View {
        Menu {
            // A picker would turn the second line into a choice of its own.
            ForEach(modes, id: \.self) { choice in
                Toggle(isOn: Binding(get: { choice == mode }, set: { _ in choose(choice) })) {
                    Text(choice.title)
                    Text(choice.detail)
                }
            }
        } label: { HomeChoice(title: mode.title, filled: false) }
        .plainMenu()
        .tint(.primary)
        .accessibilityLabel("モード: \(mode.title)")
        .accessibilityHint(mode.detail)
    }
}

struct PiRemoteRoundButton: View {
    let symbol: String
    let title: String
    var color = ChatLayout.blue
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: ChatLayout.send, weight: .bold))
                #if os(macOS)
                // Glass loses its tint in a window behind others, and the white symbol with it.
                .foregroundStyle(enabled ? Color.white : .secondary)
                .frame(width: ChatLayout.target, height: ChatLayout.target)
                .contentShape(Circle())
                .background(enabled ? (color == HomeStyle.ink ? Color(nsColor: .systemGray) : color) : HomeStyle.fill, in: .circle)
                #else
                .foregroundStyle(enabled ? HomeStyle.paper : .primary.opacity(0.68))
                .frame(width: ChatLayout.target, height: ChatLayout.target)
                .contentShape(Circle())
                .glassEffect(enabled ? .regular.tint(color).interactive() : .regular, in: .circle)
                #endif
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(title)
    }
}

// MARK: - Changes and models

struct PiRemoteModelPicker: View {
    let current: PiRemoteModel?
    let shelf: PiRemoteModelShelf
    /// Only what a new session with this one offers.
    var agent: WorkAgent?
    let load: @MainActor () async throws -> PiRemoteModels
    /// Says why a model is not in the list.
    var note: (PiRemoteModels) -> String? = { _ in nil }
    let choose: @MainActor (PiRemoteModel) async throws -> Void
    @State private var models: PiRemoteModels?
    @State private var busy = false
    @State private var error: String?
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                #if os(macOS)
                // The field of a sheet's toolbar pushes the title out of line.
                HomeSearch(placeholder: "モデルを検索", query: $search).padding(.horizontal, 20).padding(.vertical, 8)
                #endif
                if let error { Label(error, systemImage: "exclamationmark.triangle").homeColumn().padding(.vertical, 12) }
                if let models {
                    PiRemoteModelList(models: agent.map(models.offered) ?? models.models, current: current ?? models.current,
                                      shelf: shelf, search: search, note: note(models), select: select)
                } else if error == nil { ProgressView("モデルを読み込んでいます…").frame(maxHeight: .infinity) }
                else { Spacer() }
            }
            .disabled(busy)
            #if os(iOS)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "モデルを検索")
            .literalInput()
            #endif
            .navigationTitle("モデル")
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完了") { dismiss() } } }
        }
        .piRemotePrivate()
        .task {
            do {
                let found = try await load()
                shelf.choices.see(found.models)
                models = found
            } catch { self.error = PiRemoteFailure.text(error) }
        }
    }

    private func select(_ model: PiRemoteModel) {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await choose(model)
                dismiss()
            } catch { self.error = PiRemoteFailure.text(error) }
        }
    }
}

// MARK: - Approval

/// Answers in the conversation. What is too long to read here opens in the screen below.
private struct PiRemoteApprovalCard: View {
    let connection: PiRemoteConnection
    let verifier: PiRemoteVerifier
    let approval: PiRemoteApproval
    /// The keyboard leaves little room.
    let small: Bool
    let open: () -> Void
    @State private var height: CGFloat?
    @State private var reachedEnd = false
    /// A tap meant for the request before this one must not answer it.
    @State private var settled = false

    private static let radius: CGFloat = 16
    private var limit: CGFloat { small ? 100 : 240 }
    private var others: Int { (connection.transcript?.approvals.count ?? 1) - 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: open) { heading }
                .buttonStyle(.plain)
                .accessibilityLabel("承認待ち、\(PiRemoteText.line(approval.title))" + (others > 0 ? "、ほか\(others)件" : ""))
                .accessibilityHint("全文と、ほかの選択肢を開きます")
            if approval.fitsCard { content }
            TimelineView(.periodic(from: .now, by: 1)) { time in answers(time.date) }
        }
        .padding([.horizontal, .top], 14).padding(.bottom, 8)
        .background(.background, in: .rect(cornerRadius: Self.radius))
        .overlay {
            RoundedRectangle(cornerRadius: Self.radius).strokeBorder(.orange.opacity(0.7), lineWidth: 1.5)
                .allowsHitTesting(false)
        }
        .task {
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { settled = true }
        }
    }

    private var heading: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.raised.fill").foregroundStyle(.orange).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(connection.agentName) が確認を待っています" + (others > 0 ? "（ほか \(others) 件）" : ""))
                    .font(.callout.weight(.semibold))
                if !approval.fitsCard {
                    Text(PiRemoteText.line(approval.title)).font(.footnote.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .multilineTextAlignment(.leading)
        .contentShape(Rectangle())
    }

    /// Everything that the screen shows, in a box that scrolls.
    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if let reason = approval.reason {
                    Text("\(connection.agentName) の説明: " + PiRemoteText.visible(reason)).font(.footnote).foregroundStyle(.secondary)
                }
                if !approval.title.isEmpty, !approval.detail.contains(approval.title) {
                    Text(PiRemoteText.visible(approval.title)).font(.footnote)
                }
                // Only what runs or changes is code: words in a fixed width are hard to read.
                if approval.diff == nil {
                    PiRemoteLines(lines: PiRemoteLine.plain(approval.detail), few: true)
                } else {
                    Text(PiRemoteText.visible(approval.detail)).font(.footnote).textSelection(.enabled)
                }
                if let diff = approval.diff { PiRemoteLines(lines: PiRemoteLine.diff(diff), few: true) }
                Text(PiRemoteText.visible(approval.tool) + " · " + PiRemoteText.visible(approval.folder))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) {
                Color.clear.frame(height: 1)
                    .onScrollVisibilityChange(threshold: 0.5) { if $0 { reachedEnd = true } }
            }
            .padding(10)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollEdgeEffectHidden(true, for: .all)
        .frame(height: min(height ?? limit, limit))
        .background(HomeStyle.fill, in: .rect(cornerRadius: 10))
    }

    private func answers(_ now: Date) -> some View {
        let seen = approval.fitsCard && reachedEnd && settled
        let rules = connection.rules(for: approval, seenAll: seen, at: now)
        let expired = approval.expires <= now
        return VStack(alignment: .leading, spacing: 2) {
            if let hint = hint(expired: expired) {
                Text(hint).font(.caption).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons(rules, seen: seen) }
                VStack(alignment: .trailing, spacing: 0) { buttons(rules, seen: seen) }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    @ViewBuilder private func buttons(_ rules: PiRemoteApprovalRules, seen: Bool) -> some View {
        button("拒否", .red.opacity(0.1), .red) { await connection.answer(approval, .deny, seenAll: seen, verifier: verifier) }
            .disabled(rules.deny != .enabled || !settled)
        if !approval.fitsCard {
            button(approval.complete ? "全文を見て許可" : "内容を見る", HomeStyle.fill, HomeStyle.ink) { open() }
        } else {
            // One of them, so that the buttons stay in a row. The screen has both.
            if rules.allowAlways != .absent {
                button("常に許可", HomeStyle.fill, HomeStyle.ink) {
                    await connection.answer(approval, .allowAlways, seenAll: seen, verifier: verifier)
                }
                .accessibilityLabel(PiRemoteApproval.alwaysTitle)
                .help(PiRemoteApproval.alwaysTitle)
                .disabled(rules.allowAlways != .enabled)
            } else if rules.allowSession != .absent {
                button("セッション中許可", HomeStyle.fill, HomeStyle.ink) {
                    await connection.answer(approval, .allowSession, seenAll: seen, verifier: verifier)
                }
                .accessibilityLabel(approval.sessionTitle)
                .help(approval.sessionTitle)
                .disabled(rules.allowSession != .enabled)
            }
            button("今回だけ許可", .blue, .white) {
                await connection.answer(approval, .allowOnce, seenAll: seen, verifier: verifier)
            }
            .disabled(rules.allowOnce != .enabled)
        }
    }

    private func hint(expired: Bool) -> String? {
        if connection.answering != nil { return "コンピュータに送っています…" }
        if expired { return "確認の期限が切れました。" }
        if approval.fitsCard, settled, !reachedEnd { return "最後までスクロールすると許可できます。" }
        return nil
    }

    private func button(_ title: String, _ color: Color, _ ink: Color, action: @escaping () async -> Void) -> some View {
        PiRemoteCardButton(title: title, color: color, ink: ink) { Task { await action() } }
    }
}

private struct PiRemoteCardButton: View {
    let title: String
    let color: Color
    let ink: Color
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Text(title).font(.footnote.weight(.semibold)).fixedSize()
                .foregroundStyle(ink)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(color, in: .capsule)
                // Small to look at, but not to hit.
                .frame(minHeight: ChatLayout.target)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
    }
}

/// Shows everything the Mac is about to do before it can be allowed.
struct PiRemoteApprovalScreen: View {
    let connection: PiRemoteConnection
    let verifier: PiRemoteVerifier
    let approval: PiRemoteApproval
    var returnToList: (() -> Void)?
    @State private var content: (detail: [PiRemoteLine], diff: WorkspaceDiff)?
    @State private var seenAll = false
    @State private var instruction = ""
    @Environment(\.dismiss) private var dismiss

    private var instructs: Bool {
        !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var outcome: PiRemoteOutcome? { connection.transcript?.outcomes[approval.id] }
    /// The Mac replaced it, or took it back while this phone was away.
    private var current: Bool { connection.transcript?.approvals.contains(approval) == true }

    private func close() {
        if let returnToList { returnToList() } else { dismiss() }
    }

    var body: some View {
        VStack(spacing: 0) {
            HomeHeader(title: "操作の確認", subtitle: connection.transcript.map { PiRemoteText.line($0.session.title) }) {
                HomeButton(title: "閉じる", symbol: "xmark", action: close)
            } trailing: { EmptyView() }
            ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        summary
                        if let content {
                            section("実行する内容", content.detail)
                            ForEach(content.diff.files) { DiffFileCard(file: $0) }
                            if !approval.complete {
                                Label("長すぎて全部を表示できないため、ここでは許可できません。コンピュータのターミナルで確かめてください。",
                                      systemImage: "exclamationmark.triangle.fill").font(.callout)
                            }
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if content != nil {
                            Color.clear.frame(height: 1)
                                .onScrollVisibilityChange(threshold: 0.5) { if $0 { seenAll = true } }
                        }
                    }
                    .homeColumn().padding(.vertical, 24)
            }
            TimelineView(.periodic(from: .now, by: 1)) { time in answers(time.date) }
        }
        .piRemotePrivate()
        .task {
            content = (PiRemoteLine.plain(approval.detail), WorkspaceDiff(lines: approval.diff.map(PiRemoteLine.diff) ?? []))
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 14) {
            WorkStatus(title: outcome?.title ?? (current ? "承認待ち" : "確認終了"),
                       waiting: current && outcome == nil, active: current && outcome == nil)
            Text(approval.diff == nil ? "この操作を許可しますか？" : "ファイルを変更しますか？")
                .font(.title2.bold()).padding(.top, 12)
            if !approval.title.isEmpty {
                Text(PiRemoteText.visible(approval.title)).lineSpacing(5).textSelection(.enabled)
            }
            if let reason = approval.reason {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(connection.agentName) の説明").font(.caption).foregroundStyle(.secondary)
                    Text(PiRemoteText.visible(reason)).lineSpacing(5).textSelection(.enabled)
                }
                .accessibilityElement(children: .combine)
            }
            HStack {
                Label(connection.mac.label, systemImage: "laptopcomputer")
                Spacer()
                Text(PiRemoteText.visible(approval.tool)).font(.footnote.monospaced())
            }.font(.subheadline.weight(.medium))
            field("フォルダ", PiRemoteText.visible(approval.folder))
        }
    }

    private func field(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.monospaced()).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    private func section(_ title: String, _ lines: [PiRemoteLine]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            PiRemoteLines(lines: lines)
                .padding(.vertical, 8)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
        }
    }

    private func answers(_ now: Date) -> some View {
        let rules = connection.rules(for: approval, seenAll: seenAll, at: now)
        let expired = approval.expires <= now
        return VStack(spacing: 10) {
            if let outcome {
                Text(outcome.title).font(.callout.weight(.medium)).padding(.vertical, 8)
                Button(action: close) { Text("閉じる").frame(maxWidth: .infinity, minHeight: 30) }
                    .buttonStyle(.bordered)
            } else if !current {
                Text("この確認は終わっているか、内容が変わりました。").font(.callout.weight(.medium)).padding(.vertical, 8)
                Button(action: close) { Text("閉じる").frame(maxWidth: .infinity, minHeight: 30) }
                    .buttonStyle(.bordered)
            } else {
                if let hint = hint(expired: expired) {
                    Text(hint).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                if rules.allowOnce != .absent && seenAll && !expired {
                    Text("「今回だけ許可」は上の操作にのみ適用されます。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                button("今回だけ許可", .allowOnce, rules.allowOnce)
                button(approval.sessionTitle, .allowSession, rules.allowSession)
                button(PiRemoteApproval.alwaysTitle, .allowAlways, rules.allowAlways)
                // The Bot gives its own work the next instruction.
                if connection.transcript?.session.bot == nil {
                    TextField("\(connection.agentName) への指示（任意）", text: $instruction, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...4)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(HomeStyle.fill, in: .rect(cornerRadius: 14))
                }
                button(instructs ? "拒否して指示を送る" : "拒否", .deny, rules.deny)
            }
        }
        .frame(maxWidth: 480)
        .padding(.horizontal, 24).padding(.vertical, 12)
        .frame(maxWidth: .infinity)
    }

    private func hint(expired: Bool) -> String? {
        if let notice = connection.notice { return notice }
        if !connection.online { return "コンピュータとつながるのを待っています。" }
        if connection.answering != nil { return "コンピュータに送っています…" }
        if expired { return "確認の期限が切れました。" }
        if approval.complete && !seenAll { return "最後まで見ると許可できます。" }
        return nil
    }

    @ViewBuilder
    private func button(_ title: String, _ decision: PiRemoteDecision, _ state: PiRemoteApprovalRules.Button) -> some View {
        if state != .absent {
            let background: Color = decision == .deny ? .red.opacity(0.08) : decision == .allowOnce ? .blue : HomeStyle.fill
            let ink: Color = decision == .deny ? .red : decision == .allowOnce ? .white : HomeStyle.ink
            HomeAction(title: title, color: background, foreground: ink) {
                Task {
                    if decision == .deny {
                        await connection.refuse(approval, saying: instruction, verifier: verifier)
                        // It arrived, or the composer has it.
                        instruction = ""
                    } else {
                        await connection.answer(approval, decision, seenAll: seenAll, verifier: verifier)
                    }
                    if outcome?.by == .phone { returnToList?() }
                }
            }
            .disabled(state != .enabled)
        }
    }
}
