import SwiftUI
import UniformTypeIdentifiers

/// The conversation before its first message. The computer, the project, the
/// model and the mode are chosen around the composer. Nothing starts until it is sent.
struct PiRemoteNewSessionScreen: View {
    let library: PiRemoteLibrary
    let workspace: WorkspaceState
    @Bindable var draft: WorkRequest
    let dictation: Dictation?
    @State private var sheet: Sheet?
    @State private var models: PiRemoteModels?
    @State private var loadingModels = false
    /// Counts up to ask the computer for its models again.
    @State private var tries = 0
    @State private var confirmCloud = false
    @State private var namingBranch = false
    /// Opened to speak. Recording starts later, after the permission.
    @State private var spoken = false
    /// Kept for the next session, as people tend to work one way.
    @AppStorage("workspace.newWorktree") private var prefersWorktree = false
    @FocusState private var focused: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    private enum Sheet: String, Identifiable {
        case folders, models, repositories
        var id: String { rawValue }
    }

    private var cloud: WorkspaceCloud { workspace.cloud }
    private var isCloud: Bool { draft.computer == .cloud }
    private var connection: PiRemoteConnection? {
        guard case .mac(let host) = draft.computer else { return nil }
        return library.connections[host]
    }
    private var name: String? {
        if isCloud { return "クラウド" }
        guard case .mac(let host) = draft.computer else { return nil }
        return library.macs.first { $0.id == host }?.label
    }
    private var folder: PiRemoteFolder? {
        guard let path = draft.folder else { return nil }
        return connection?.folders.first { $0.path == path }
    }
    private var worktree: Bool { prefersWorktree && folder?.newWorktree == true }
    private var photos: WorkPhotos { isCloud ? .none : WorkPhotos(connection: connection) }
    /// This Mac can add one of its folders even before it has any session.
    private var canAddFolder: Bool {
        guard !isCloud, let connection else { return false }
        return library.isLocal(connection.mac) && connection.supportsFolderAdd
    }
    private var canChooseFolder: Bool {
        guard !isCloud, let connection else { return false }
        return !connection.folders.isEmpty || canAddFolder
    }
    private var canSend: Bool {
        // Photos may go without text, to a computer that takes them.
        guard !draft.submitting, library.unlocked, library.presented, (dictation?.phase ?? .idle) == .idle,
              !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.images.isEmpty,
              draft.images.isEmpty || photos == .available else { return false }
        if isCloud { return cloud.permissions?.canStart == true && CloudRepository.valid(draft.folder ?? "") }
        return connection?.online == true && connection?.supportsAIReview == true && folder != nil
            && (draft.agent == .pi || model != nil)
    }
    /// Chosen for this session, or for one before it.
    private var chosenModel: PiRemoteModel? {
        draft.model ?? (connection?.supportsModelChoice == true ? library.choices.model(draft.agent, in: models) : nil)
    }
    private var model: PiRemoteModel? { chosenModel ?? models?.usual(draft.agent) }
    private var modelName: String {
        let selection = model
        return selection?.name?.mobileModelName ?? selection?.id ?? "モデル"
    }
    private var projectName: String? {
        isCloud ? draft.folder.flatMap { URL(string: $0)?.lastPathComponent } : folder.map { PiRemoteText.line($0.name) }
    }

    var body: some View {
        content
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { focused = false }
        .safeAreaBar(edge: .top, spacing: 0) {
            HomeHeader(title: projectName ?? "新しいセッション", subtitle: name.map { PiRemoteText.line($0) }) {
                HomeBack { workspace.closeRequest(in: library) }
            } trailing: {
                if workspace.drafts.count > 1 {
                    Menu {
                        ForEach(workspace.drafts) { item in
                            Button(PiRemoteText.line(item.text, limit: 30).isEmpty ? "新しいセッション" : PiRemoteText.line(item.text, limit: 30)) {
                                workspace.show(item, in: library)
                            }
                        }
                    } label: { HomeIcon(symbol: "doc.on.doc") }.plainMenu().accessibilityLabel("依頼の下書き")
                }
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) { bottom }
        .disabled(draft.submitting)
        .sheet(item: $sheet) { sheet in
            Group {
            switch sheet {
            case .folders:
                if let connection {
                    PiRemoteFolderPicker(connection: connection, selected: folder, choose: { picked in
                        if picked != folder { draft.model = nil }
                        draft.folder = picked.path
                        library.choices.choose(draft.computer, folder: picked.path)
                    }, canAdd: library.isLocal(connection.mac) && connection.supportsFolderAdd)
                }
            case .models:
                if let folder, let connection {
                    PiRemoteModelPicker(current: model, shelf: library.modelShelf, agent: draft.agent, load: {
                        if let models, models.otherUnavailable != true, !models.of(draft.agent).isEmpty { return models }
                        return try await connection.models(folder: folder.path)
                    }, note: { models in
                        guard draft.agent == .pi, models.of(.antigravity).isEmpty else { return nil }
                        return "Antigravity のモデルを取得できませんでした。エージェントで Antigravity を選ぶと、もう一度確認できます。"
                    }, choose: {
                        draft.choose($0)
                        library.choices.choose($0)
                    })
                }
            case .repositories:
                if let api = cloud.api {
                    RepositoryPicker(api: api, canClonePrivate: cloud.permissions?.canClonePrivateRepositories == true) { repository in
                        draft.folder = repository.id
                        draft.branch = repository.defaultBranch
                        library.choices.choose(.cloud, folder: repository.id, branch: repository.defaultBranch)
                    }
                }
            }
            }
            .homeSheetSize()
        }
        .onAppear {
            chooseDefault()
            if workspace.microphone, let dictation {
                workspace.microphone = false
                spoken = true
                if dictation.phase == .idle { dictation.toggle { _ in } }
            }
        }
        .task {
            // The keyboard waits for the screen to arrive.
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled, !spoken, (dictation?.phase ?? .idle) == .idle, library.path.last == .new, sheet == nil { focused = true }
        }
        .alert("ブランチ", isPresented: $namingBranch) {
            TextField("既定のブランチ", text: $draft.branch).literalInput()
            Button("完了") {}
        }
        .onChange(of: cloud.permissions) { chooseDefault() }
        .onChange(of: cloud.loading) { chooseDefault() }
        .onChange(of: library.macs) { chooseDefault() }
        .onChange(of: connection?.folders, initial: true) { selectFolder() }
        .onChange(of: connection?.sessions != nil) { selectFolder() }
        .onChange(of: draft.computer) { selectFolder() }
        .task(id: [connection?.mac.id, folder?.path, connection?.online == true ? "ready" : nil, String(tries)]) {
            models = nil
            loadingModels = false
            guard let folder, let connection, connection.online, connection.supportsModelChoice else { return }
            loadingModels = true
            let result = try? await connection.models(folder: folder.path)
            if !Task.isCancelled {
                models = result
                loadingModels = false
            }
        }
    }

    /// Keep the displayed directory stable even when the Mac reports a
    /// newer session or reorders the available folders during editing.
    private func selectFolder() {
        guard draft.folder == nil else { return }
        let kept = library.choices[draft.computer]
        if isCloud {
            draft.folder = kept.folder
            draft.branch = kept.branch ?? ""
            return
        }
        guard let connection else { return }
        if let folder = kept.folder, connection.folders.contains(where: { $0.path == folder }) { return draft.folder = folder }
        guard let sessions = connection.sessions else { return }
        // The one used last, and a worktree only without another.
        let last = (sessions.filter { $0.worktree != true }.max { $0.updatedAt < $1.updatedAt }
            ?? sessions.max { $0.updatedAt < $1.updatedAt })?.folder
        if let last, connection.folders.contains(where: { $0.path == last }) { draft.folder = last }
        else if connection.folders.count == 1 { draft.folder = connection.folders.first?.path }
    }

    private func chooseDefault() {
        guard draft.computer == nil else { return }
        switch library.choices.computer {
        case .mac(let host) where library.macs.contains(where: { $0.id == host && library.registered($0) }) && reachable(host):
            return select(.mac(host))
        case .cloud where cloud.permissions?.canStart == true:
            return select(.cloud)
        // Whether it can start work is still being asked.
        case .cloud where cloud.loading:
            return
        default: break
        }
        if let preferred = library.macs.first(where: { library.connections[$0.id]?.online == true })
            ?? library.macs.first(where: library.registered) {
            select(.mac(preferred.id))
        } else if cloud.permissions?.canStart == true { select(.cloud) }
    }

    /// One that is off gives way to one that can start now.
    private func reachable(_ host: String) -> Bool {
        switch library.connections[host]?.status {
        case .online, .connecting: true
        default: !library.connections.values.contains { $0.online }
        }
    }

    private func select(_ computer: WorkComputer) { draft.select(computer, choices: library.choices) }

    private func pick(_ computer: WorkComputer) {
        select(computer)
        library.choices.choose(computer)
    }

    @ViewBuilder private var content: some View {
        if draft.submitting {
            ScrollView {
                VStack(alignment: .trailing, spacing: 4) {
                    if !draft.images.isEmpty { PiRemoteImageRow(images: draft.images.map(\.data)).opacity(0.6) }
                    if !draft.text.isEmpty { HomeBubble(text: draft.text).opacity(0.6) }
                    Text(!isCloud && worktree ? "worktree を作って開始しています…" : "開始しています…").font(.caption).foregroundStyle(.secondary)
                }
                .homeColumn().padding(.vertical, 16)
            }
        } else {
            Text("何を頼みますか？").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
        }
    }

    private var bottom: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if let notice = draft.notice { ComposerNotice(text: notice) { draft.notice = nil } }
                status
            }
            .homeColumn()
            place
            composer
        }
        .padding(.top, 6)
    }

    /// Why this can't start yet.
    @ViewBuilder private var status: some View {
        if let connection {
            if !connection.online { PiRemoteStatus(connection: connection) }
            else if !connection.supportsAIReview { PiRemoteUpdateNeeded() }
            else if connection.folders.isEmpty && canAddFolder {
                hint("「フォルダを選択」から作業するフォルダを追加してください。")
            }
            else if connection.folders.isEmpty { hint("利用できるフォルダがありません。") }
            else if draft.folder != nil && folder == nil { hint("選択したフォルダは利用できません。選び直してください。") }
            else if !connection.supportsModeChoice || !connection.supportsModelChoice {
                hint("開始前にモデルとモードを選ぶには、コンピュータの pi-remote を更新してください。")
            } else if draft.agent != .pi && model == nil && folder != nil {
                if loadingModels { hint("\(draft.agent.name) の準備を確認しています…") }
                else {
                    hint("このコンピュータで \(draft.agent.name) を使えません。インストールとサインインを確認してください。")
                    Button { tries += 1 } label: {
                        Text("もう一度確認").font(.footnote.weight(.semibold)).frame(minHeight: ChatLayout.target).contentShape(Rectangle())
                    }.rowButton()
                }
            }
        } else if !isCloud {
            if library.enabled {
                Button("コンピュータを追加", systemImage: "plus") { workspace.pairing = true }.frame(minHeight: ChatLayout.target)
            } else if let problem = cloud.problem ?? library.error {
                hint(problem)
            } else if !cloud.loading {
                hint("現在、作業を開始できるコンピュータがありません。")
            }
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Who does the work, and where it happens.
    private var place: some View {
        // Side by side where they fit. A phone shows all of them in two lines, as nobody looks for
        // a choice past the edge.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { who; project }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) { who }
                HStack(spacing: 8) { project }
            }
        }
        .buttonStyle(.plain).tint(.primary)
        .padding(.horizontal, 20)
        .frame(maxWidth: ChatLayout.columnWidth, alignment: .leading).frame(maxWidth: .infinity)
    }

    @ViewBuilder private var who: some View {
        if isCloud || connection?.supportsModelChoice == true || draft.agent != .pi {
            Menu {
                Picker("エージェント", selection: Binding(get: { draft.agent }, set: {
                    draft.select($0)
                    library.choices.choose($0)
                })) {
                    ForEach(isCloud ? WorkAgent.cloud : WorkAgent.allCases, id: \.self) { agent in
                        Label(agent.name, image: agent.icon).tag(agent)
                    }
                }
            } label: {
                chip(draft.agent.name) { Image(draft.agent.icon).resizable().scaledToFit().frame(width: 16, height: 16) }
            }.plainMenu().accessibilityLabel("エージェント: \(draft.agent.name)")
        }
        Menu {
            ForEach(library.macs) { mac in
                Button { pick(.mac(mac.id)) } label: {
                    Label(mac.label, systemImage: draft.computer == .mac(mac.id) ? "checkmark" : "laptopcomputer")
                }.disabled(!library.registered(mac))
            }
            if cloud.api != nil {
                Button { pick(.cloud) } label: {
                    Label("クラウド", systemImage: isCloud ? "checkmark" : "cloud")
                }.disabled(cloud.permissions?.canStart != true)
            }
            if library.enabled {
                Button("コンピュータを追加", systemImage: "plus") { workspace.pairing = true }
            }
            Button("コンピュータを管理", systemImage: "desktopcomputer") { library.path.append(.computers) }
        } label: { chip(isCloud ? "cloud" : "laptopcomputer", name.map { PiRemoteText.line($0) } ?? "コンピュータを選択") }
            .plainMenu()
            .accessibilityLabel("コンピュータ: \(name ?? "未選択")")
    }

    @ViewBuilder private var project: some View {
        Button { sheet = isCloud ? .repositories : .folders } label: {
            chip("folder", projectName ?? (isCloud ? "リポジトリを選択" : "フォルダを選択"))
        }
        .disabled(isCloud ? cloud.permissions?.canStart != true : !canChooseFolder)
        .accessibilityLabel("プロジェクト: \(projectName ?? "未選択")")
        .accessibilityHint(folder.map { PiRemoteText.line($0.shortPath) } ?? "")
        if !isCloud, folder?.newWorktree == true {
            Menu {
                Picker("作業する場所", selection: $prefersWorktree) {
                    Label("このフォルダで作業", systemImage: "folder").tag(false)
                    Label("新しい worktree で作業", systemImage: "arrow.triangle.branch").tag(true)
                }
            } label: {
                chip("arrow.triangle.branch", worktree ? "新しい worktree" : "このフォルダ")
            }
            .plainMenu()
            // A long name of a folder is cut first.
            .layoutPriority(1)
            .accessibilityLabel("作業する場所: \(worktree ? "新しい worktree" : "このフォルダ")")
            .accessibilityHint("新しい worktree は、既定のブランチの最新から作ります")
        }
        if isCloud, draft.folder != nil {
            Button { namingBranch = true } label: {
                chip("arrow.triangle.branch", draft.branch.isEmpty ? "既定のブランチ" : PiRemoteText.line(draft.branch))
            }.accessibilityLabel("ブランチ: \(draft.branch.isEmpty ? "既定" : draft.branch)")
        }
    }

    private func chip(_ symbol: String, _ title: String) -> some View {
        chip(title) { Image(systemName: symbol) }
    }

    private func chip(_ title: String, @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: 6) {
            icon().foregroundStyle(.secondary)
            Text(title).lineLimit(1).truncationMode(.middle)
            Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
        }
        #if os(macOS)
        .foregroundStyle(HomeStyle.ink).padding(.horizontal, 10).frame(minHeight: 24)
        #else
        .font(.subheadline.weight(.medium)).foregroundStyle(HomeStyle.ink)
        .padding(.horizontal, 12).frame(minHeight: 38)
        #endif
        .background(HomeStyle.fill, in: Capsule())
        .frame(minHeight: ChatLayout.target).contentShape(Rectangle())
    }

    private var composer: some View {
        // The message moves to the conversation while it is sent.
        let text = draft.submitting ? .constant("") : $draft.text
        return VStack(alignment: .leading, spacing: 0) {
            if let dictation { HomeDictationStatus(dictation: dictation) }
            if !draft.submitting { WorkImageStrip(images: $draft.images, photos: photos) }
            HomeComposerRows(focused: true, twoActions: dictation != nil) {
                TextField("作業を依頼する", text: text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...(typeSize.isAccessibilitySize ? 3 : 8)).focused($focused)
                    .sendsOnReturn(start)
            } controls: {
                WorkAttachMenu(text: $draft.text, images: $draft.images, photos: photos)
                if !isCloud, let connection {
                    Button { sheet = .models } label: { HomeChoice(title: modelName) }
                        .buttonStyle(.plain)
                        .disabled(!connection.online || !connection.supportsModelChoice || folder == nil
                                  || (draft.agent != .pi && model == nil))
                    PiRemoteModeMenu(mode: draft.mode, modes: connection.modes, choose: select)
                        .disabled(!connection.online || !connection.supportsModeChoice)
                }
                Spacer(minLength: 0)
                if let dictation { HomeMicrophone(dictation: dictation, text: $draft.text) { focused = false } }
                PiRemoteRoundButton(symbol: "arrow.up", title: name.map { "\($0)で開始" } ?? "開始",
                                    color: HomeStyle.send, enabled: canSend) {
                    start()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .confirmationDialog("クラウドで作業を開始しますか？", isPresented: $confirmCloud, titleVisibility: .visible) {
                    Button("クラウドで開始") { if isCloud { send() } }
                    Button("キャンセル", role: .cancel) {}
                } message: {
                    Text("\(draft.folder ?? "")\n\(cloudNotice)")
                }
            }
        }
        .homeSurface().homeColumn(inset: 20).padding(.bottom, 6)
    }

    private var cloudNotice: String {
        "クラウドでは個別の承認なしで作業します。自動のプッシュやプルリクエスト作成は行いません。上限は20ターン、10米ドルです。依頼内容はテナント内で共有される場合があります。"
    }

    private func select(_ mode: PiRemoteMode) {
        guard draft.mode != mode else { return }
        draft.notice = nil
        let computer = draft.computer
        guard mode == .auto else {
            draft.mode = mode
            return library.choices.choose(mode, on: computer)
        }
        Task {
            guard await verify(fresh: true) != nil, computer == draft.computer, !draft.submitting,
                  library.unlocked, library.path.last == .new, workspace.request === draft else { return }
            draft.mode = .auto
            library.choices.choose(.auto, on: computer)
        }
    }

    private func verify(fresh: Bool) async -> ContinuousClock.Instant? {
        do { return try await library.verifier.verify(fresh: fresh) }
        catch PiRemoteVerifier.Failure.noPasscode { draft.notice = PiRemoteVerifier.needsPasscode }
        catch {}
        return nil
    }

    private func start() {
        guard canSend else { return }
        if isCloud { confirmCloud = true } else { send() }
    }

    private func send() {
        guard canSend else { return }
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let images = draft.images
        let mac = connection
        let path = folder?.path
        let worktree = worktree
        // The computer has its own default for pi-rs.
        let model = draft.agent == .pi ? chosenModel : self.model
        // A session may also start from a project in the list, without choosing one here.
        library.choices.choose(draft.computer, folder: draft.folder,
                               branch: isCloud ? draft.branch.trimmingCharacters(in: .whitespacesAndNewlines) : nil)
        draft.notice = nil
        draft.submitting = true
        focused = false
        Task {
            defer { draft.submitting = false }
            do {
                if let mac, let path {
                    let mode = draft.mode
                    let verified = mode == .auto ? await verify(fresh: false) : nil
                    guard mode != .auto || verified != nil, library.unlocked, library.presented,
                          library.connections[mac.mac.id] === mac, library.path.last == .new,
                          workspace.request === draft else { return }
                    let id = try await mac.create(folder: path, text: text, images: images, model: model, mode: mode,
                                                  worktree: worktree, verifiedUntil: verified)
                    workspace.finish(draft, path: [.mac(mac.mac.id), .session(id)], in: library)
                } else if isCloud, let api = cloud.api, let permissions = cloud.permissions, let url = draft.folder,
                          library.unlocked, library.presented, library.path.last == .new, workspace.request === draft {
                    let action = WorkspaceCloudAPI.Action.start(repository: url,
                        branch: draft.branch.trimmingCharacters(in: .whitespacesAndNewlines), agent: draft.agent.word)
                    let id = try await api.submit(text, action: action, permissions: permissions)
                    workspace.finish(draft, path: [.cloud(id)], in: library)
                }
            } catch PiRemoteFailure.ended {
                return
            } catch PiRemoteFailure.uncertain {
                draft.notice = "作業が始まったか確認できませんでした。再送する前に一覧を確認してください。"
            } catch {
                if isCloud {
                    draft.notice = WorkspaceCloud.message(error) + " 再送する前に、作業が開始されていないか一覧を確認してください。"
                } else { draft.notice = PiRemoteFailure.text(error) }
            }
        }
    }
}

/// The remote protocols accept a prompt, not an upload. Insert the actual
/// text in the editable draft, so it is visible before it leaves the phone.
struct WorkTextImport: View {
    @Binding var text: String
    @State private var importing = false
    @State private var problem: String?

    static let types: [UTType] = [.text, .sourceCode, .json]

    var body: some View {
        HomeButton(title: "テキストファイルを挿入", symbol: "plus", surrounded: false) { importing = true }
            .fileImporter(isPresented: $importing, allowedContentTypes: Self.types) { result in
                do { try Self.insert(result.get(), into: &text) } catch { problem = error.localizedDescription }
            }
            .alert("ファイルを追加できません", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("閉じる", role: .cancel) {}
            } message: { Text(problem ?? "") }
    }

    static func insert(_ url: URL, into text: inout String) throws {
        let file = try AttachmentLoader.load(url: url)
        guard !file.isImage, let contents = String(data: file.data, encoding: .utf8) else {
            throw AttachmentError.unsupported(file.filename)
        }
        guard file.data.count <= AttachmentLoader.maximumTotalBytes else { throw AttachmentError.tooLarge }
        text += (text.isEmpty ? "" : "\n\n") + file.filename + "\n" + contents
    }
}

private struct RepositoryPicker: View {
    let api: WorkspaceCloudAPI
    let canClonePrivate: Bool
    let choose: (CloudRepository) -> Void
    @State private var query = ""
    @State private var repos: [CloudRepository] = []
    @State private var page = 1
    @State private var hasMore = false
    @State private var loading = false
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(repos) { repo in
                    Button {
                        choose(repo)
                        dismiss()
                    } label: {
                        Label(repo.name, systemImage: repo.isPrivate ? "lock" : "folder")
                    }.rowButton().disabled(repo.isPrivate && !canClonePrivate)
                }
                if let problem { Text(problem).foregroundStyle(.secondary) }
                if loading { ProgressView() }
                else if hasMore { Button("さらに読み込む") { page += 1 } }
                else if repos.isEmpty { Text("選べるリポジトリがありません。").foregroundStyle(.secondary) }
                if !canClonePrivate { Text("公開リポジトリのみ使用できます。").font(.caption) }
            }
            .navigationTitle("リポジトリ").inlineTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } } }
            .searchable(text: $query, prompt: "GitHub で検索")
            .literalInput()
            .onChange(of: query) { page = 1; repos = [] }
            .task(id: "\(page):\(query)") {
                loading = true
                problem = nil
                defer { if !Task.isCancelled { loading = false } }
                do {
                    if !query.isEmpty { try await Task.sleep(for: .milliseconds(300)) }
                    let result = try await api.repositories(search: query, page: page)
                    try Task.checkCancellation()
                    if page == 1 { repos = [] }
                    let existing = Set(repos.map(\.id))
                    repos += result.repositories.filter { CloudRepository.valid($0.id) && !existing.contains($0.id) }
                    hasMore = result.hasNextPage
                } catch {
                    if !Task.isCancelled { problem = WorkspaceCloud.message(error) }
                }
            }
        }.piRemotePrivate()
    }
}
