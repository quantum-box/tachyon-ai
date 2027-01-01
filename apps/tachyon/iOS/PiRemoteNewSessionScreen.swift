import SwiftUI

/// A hand-off stays editable until the user presses the named Start button.
struct PiRemoteNewSessionScreen: View {
    let library: PiRemoteLibrary
    let workspace: WorkspaceState
    @Bindable var draft: WorkRequest
    let dictation: Dictation?
    @State private var sheet: Sheet?
    @State private var models: PiRemoteModels?
    @State private var confirmCloud = false
    @State private var small = false
    @FocusState private var focused: Bool

    private enum Sheet: String, Identifiable {
        case folders, models, repositories, prompt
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
    private var canSend: Bool {
        guard !draft.submitting, library.unlocked, library.presented,
              (dictation?.phase ?? .idle) == .idle, !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if isCloud { return cloud.permissions?.canStart == true && CloudRepository.valid(draft.folder ?? "") }
        return connection?.online == true && connection?.supportsAIReview == true && folder != nil
    }
    private var modelName: String {
        let selection = draft.model ?? models?.current
        return selection?.name?.mobileModelName ?? selection?.id ?? "Mac の設定"
    }

    var body: some View {
        VStack(spacing: 0) {
            HomeHeader(title: "新しいセッション") {
                HomeButton(title: "閉じる", symbol: "xmark") { workspace.closeRequest(in: library) }
            } trailing: {
                if workspace.drafts.count > 1 {
                    Menu {
                        ForEach(workspace.drafts) { item in
                            Button(PiRemoteText.line(item.text, limit: 30).isEmpty ? "新しいセッション" : PiRemoteText.line(item.text, limit: 30)) {
                                workspace.show(item, in: library)
                            }
                        }
                    } label: { HomeIcon(symbol: "doc.on.doc") }.accessibilityLabel("依頼の下書き")
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("作業環境").font(.subheadline.bold()).padding(.top, small ? 16 : 30).padding(.bottom, small ? 4 : 14)
                    environment
                    Text("依頼内容").font(.subheadline.bold()).padding(.top, small ? 18 : 40).padding(.bottom, small ? 8 : 16)
                    prompt
                    options.padding(.top, small ? 12 : 28)
                }
                .homeColumn().padding(.bottom, 14)
            }
            .scrollDismissesKeyboard(.interactively)
            VStack(spacing: 8) {
                if let notice = draft.notice { ComposerNotice(text: notice) { draft.notice = nil } }
                if let dictation { HomeDictationStatus(dictation: dictation) }
                HomeAction(title: draft.submitting ? "開始しています…" : name.map { "\($0)で開始" } ?? "コンピュータを選択",
                           symbol: "arrow.up", busy: draft.submitting) {
                    if isCloud { confirmCloud = true } else { send() }
                }
                    .disabled(!canSend).keyboardShortcut(.return, modifiers: .command)
                    .confirmationDialog("クラウドで作業を開始しますか？", isPresented: $confirmCloud, titleVisibility: .visible) {
                        Button("クラウドで開始") { if isCloud { send() } }
                        Button("キャンセル", role: .cancel) {}
                    } message: {
                        Text("\(draft.folder ?? "")\n\(cloudNotice)")
                    }
            }
            .homeColumn().padding(.vertical, 12)
        }
        .disabled(draft.submitting)
        .onGeometryChange(for: Bool.self) { $0.size.height < 760 } action: { small = $0 }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .prompt:
                NavigationStack {
                    TextEditor(text: $draft.text)
                        .font(.body).lineSpacing(5).padding(.horizontal, 18)
                        .navigationTitle("依頼内容").navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) { Button("完了") { self.sheet = nil } }
                        }
                }.piRemotePrivate()
            case .folders:
                if let connection {
                    PiRemoteFolderPicker(folders: connection.folders, selected: folder) { picked in
                        if picked != folder { draft.model = nil }
                        draft.folder = picked.path
                    }
                }
            case .models:
                if let folder, let connection {
                    PiRemoteModelPicker(current: draft.model ?? models?.current, load: {
                        if let models, models.otherUnavailable != true { return models }
                        return try await connection.models(folder: folder.path)
                    }, choose: { draft.model = $0 })
                }
            case .repositories:
                if let api = cloud.api {
                    RepositoryPicker(api: api, canClonePrivate: cloud.permissions?.canClonePrivateRepositories == true) { repository in
                        draft.folder = repository.id
                        draft.branch = repository.defaultBranch
                    }
                }
            }
        }
        .onAppear {
            chooseDefault()
            if workspace.microphone, let dictation {
                workspace.microphone = false
                if dictation.phase == .idle { dictation.toggle { _ in } }
            }
        }
        .onChange(of: cloud.permissions) { chooseDefault() }
        .onChange(of: library.macs) { chooseDefault() }
        .onChange(of: connection?.folders, initial: true) { selectFolder() }
        .onChange(of: connection?.sessions != nil) { selectFolder() }
        .onChange(of: draft.computer) { selectFolder() }
        .task(id: [connection?.mac.id, folder?.path, connection?.online == true ? "ready" : nil]) {
            models = nil
            guard let folder, let connection, connection.online, connection.supportsModelChoice else { return }
            let result = try? await connection.models(folder: folder.path)
            if !Task.isCancelled { models = result }
        }
    }

    /// Keep the displayed directory stable even when the Mac reports a
    /// newer session or reorders the available folders during editing.
    private func selectFolder() {
        guard let connection, draft.folder == nil, let sessions = connection.sessions else { return }
        let last = sessions.max { $0.updatedAt < $1.updatedAt }?.folder
        if let last, connection.folders.contains(where: { $0.path == last }) { draft.folder = last }
        else if connection.folders.count == 1 { draft.folder = connection.folders.first?.path }
    }

    private func chooseDefault() {
        guard draft.computer == nil else { return }
        if let preferred = library.macs.first(where: { library.connections[$0.id]?.online == true })
            ?? library.macs.first(where: library.registered) {
            draft.select(.mac(preferred.id))
        } else if cloud.permissions?.canStart == true { draft.select(.cloud) }
    }

    @ViewBuilder private var environment: some View {
        Menu {
            ForEach(library.macs) { mac in
                Button { draft.select(.mac(mac.id)) } label: {
                    Label(mac.label, systemImage: draft.computer == .mac(mac.id) ? "checkmark" : "laptopcomputer")
                }.disabled(!library.registered(mac))
            }
            if cloud.api != nil {
                Button { draft.select(.cloud) } label: {
                    Label("クラウド", systemImage: isCloud ? "checkmark" : "cloud")
                }.disabled(cloud.permissions?.canStart != true)
            }
            if library.enabled {
                Button("Mac を追加", systemImage: "plus") { workspace.pairing = true }
            }
            Button("コンピュータを管理", systemImage: "desktopcomputer") { library.path.append(.computers) }
        } label: {
            HomeRow(symbol: isCloud ? "cloud" : "laptopcomputer", title: "コンピュータ", detail: name ?? "選択")
        }
        Divider().padding(.leading, 44)
        Button { sheet = isCloud ? .repositories : .folders } label: {
            HomeRow(symbol: "folder", title: "プロジェクト",
                    detail: isCloud ? draft.folder?.replacingOccurrences(of: "https://github.com/", with: "") ?? "リポジトリを選択"
                    : folder.map { PiRemoteText.line($0.name) } ?? "フォルダを選択")
        }
        .buttonStyle(.plain).disabled(isCloud ? cloud.permissions?.canStart != true : connection?.folders.isEmpty != false)
        if isCloud, draft.folder != nil {
            HStack {
                Label("ブランチ", systemImage: "arrow.triangle.branch")
                TextField("既定のブランチ", text: $draft.branch).multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }.font(.subheadline).frame(minHeight: 44)
        } else if let folder, connection?.folders.filter({ $0.name == folder.name }).count ?? 0 > 1 {
            Text(PiRemoteText.line(folder.shortPath)).font(.caption.monospaced()).foregroundStyle(.secondary)
        }
        if let connection {
            if !connection.online { PiRemoteStatus(connection: connection) }
            else if !connection.supportsAIReview { PiRemoteUpdateNeeded() }
            else if connection.folders.isEmpty { Text("利用できるフォルダがありません。").foregroundStyle(.secondary) }
            else if draft.folder != nil && folder == nil {
                Text("選択したフォルダは利用できません。選び直してください。").font(.footnote)
            }
        } else if !isCloud {
            if library.enabled {
                Button("Mac を追加", systemImage: "plus") { workspace.pairing = true }.frame(minHeight: 44)
            } else if let problem = cloud.problem ?? library.error {
                Text(problem).font(.footnote).foregroundStyle(.secondary)
            } else if !cloud.loading {
                Text("現在、作業を開始できるコンピュータがありません。").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var prompt: some View {
        VStack(spacing: 12) {
            let preview = !focused && !draft.text.isEmpty
            ZStack(alignment: .topLeading) {
                TextField("作業を依頼する", text: $draft.text, axis: .vertical)
                    .lineLimit(3...(small ? 4 : 5)).focused($focused)
                    .foregroundStyle(preview ? Color.clear : HomeStyle.ink)
                if preview {
                    Text(draft.text).lineSpacing(5).lineLimit(small ? 4 : 5)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: small ? 96 : 140, alignment: .topLeading)
            .padding(.horizontal, 10)
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            HStack {
                WorkTextImport(text: $draft.text)
                Spacer()
                if !draft.text.isEmpty {
                    Button {
                        focused = false
                        sheet = .prompt
                    } label: {
                        Label("全文を確認", systemImage: "arrow.up.left.and.arrow.down.right")
                            .font(.footnote.weight(.medium)).foregroundStyle(HomeStyle.muted).frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                }
                if let dictation { HomeMicrophone(dictation: dictation, text: $draft.text) { focused = false } }
            }
        }
        .padding(.horizontal, 8).padding(.top, 20).padding(.bottom, 8)
        .background(HomeStyle.panel, in: .rect(cornerRadius: 24))
    }

    private var cloudNotice: String {
        "クラウドでは個別の承認なしで作業します。自動のプッシュやプルリクエスト作成は行いません。上限は20ターン、10米ドルです。依頼内容はテナント内で共有される場合があります。"
    }

    @ViewBuilder private var options: some View {
        if isCloud {
            Menu {
                Picker("エージェント", selection: $draft.agent) {
                    Text("pi-rs").tag("pi")
                    Text("Codex").tag("codex")
                }
            } label: {
                HomeRow(symbol: "sparkle", title: "エージェント", detail: draft.agent == "pi" ? "pi-rs" : "Codex")
            }
            Divider().padding(.leading, 44)
            HomeRow(symbol: "slider.horizontal.3", title: "承認モード", detail: "自動実行", chevron: false)
            Text(cloudNotice)
                .font(.footnote).lineSpacing(4).foregroundStyle(.secondary)
        } else if let connection {
            Button { sheet = .models } label: {
                HomeRow(symbol: "sparkle", title: "モデル", detail: modelName, chevron: connection.supportsModelChoice)
            }.buttonStyle(.plain).disabled(!connection.online || !connection.supportsModelChoice || folder == nil)
            Divider().padding(.leading, 44)
            Menu {
                ForEach(connection.modes, id: \.self) { choice in
                    Button { select(choice) } label: {
                        Label(choice.title, systemImage: draft.mode == choice ? "checkmark" : choice.symbol)
                        Text(choice.detail)
                    }
                }
            } label: {
                HomeRow(symbol: "slider.horizontal.3", title: "承認モード", detail: draft.mode.title,
                        chevron: connection.supportsModeChoice)
            }.disabled(!connection.online || !connection.supportsModeChoice)
            Text(draft.mode.detail + "。").font(.footnote).foregroundStyle(HomeStyle.muted).lineSpacing(5)
            if connection.online && (!connection.supportsModeChoice || !connection.supportsModelChoice) {
                Text("開始前にモデルとモードを選ぶには、Mac の pi-remote を更新してください。")
                    .font(.footnote).foregroundStyle(.secondary).padding(.top, 6)
            }
        }
    }

    private func select(_ mode: PiRemoteMode) {
        guard draft.mode != mode else { return }
        draft.notice = nil
        guard mode == .auto else { return draft.mode = mode }
        let computer = draft.computer
        Task {
            guard await verify(fresh: true) != nil, computer == draft.computer, !draft.submitting,
                  library.unlocked, library.path.last == .new, workspace.request === draft else { return }
            draft.mode = .auto
        }
    }

    private func verify(fresh: Bool) async -> ContinuousClock.Instant? {
        do { return try await library.verifier.verify(fresh: fresh) }
        catch PiRemoteVerifier.Failure.noPasscode { draft.notice = PiRemoteVerifier.needsPasscode }
        catch {}
        return nil
    }

    private func send() {
        guard canSend else { return }
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let mac = connection
        let path = folder?.path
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
                    let id = try await mac.create(folder: path, text: text, model: draft.model, mode: mode, verifiedUntil: verified)
                    workspace.finish(draft, path: [.mac(mac.mac.id), .session(id)], in: library)
                } else if isCloud, let api = cloud.api, let permissions = cloud.permissions, let url = draft.folder,
                          library.unlocked, library.presented, library.path.last == .new, workspace.request === draft {
                    let action = WorkspaceCloudAPI.Action.start(repository: url,
                        branch: draft.branch.trimmingCharacters(in: .whitespacesAndNewlines), agent: draft.agent)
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

    var body: some View {
        HomeButton(title: "テキストファイルを挿入", symbol: "plus", surrounded: false) { importing = true }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.text, .sourceCode, .json]) { result in
                do {
                    let file = try AttachmentLoader.load(url: result.get())
                    guard !file.isImage, let contents = String(data: file.data, encoding: .utf8) else {
                        throw AttachmentError.unsupported(file.filename)
                    }
                    guard file.data.count <= AttachmentLoader.maximumTotalBytes else { throw AttachmentError.tooLarge }
                    text += (text.isEmpty ? "" : "\n\n") + file.filename + "\n" + contents
                } catch { problem = error.localizedDescription }
            }
            .alert("ファイルを追加できません", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("閉じる", role: .cancel) {}
            } message: { Text(problem ?? "") }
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
                    }.disabled(repo.isPrivate && !canClonePrivate)
                }
                if let problem { Text(problem).foregroundStyle(.secondary) }
                if loading { ProgressView() }
                else if hasMore { Button("さらに読み込む") { page += 1 } }
                else if repos.isEmpty { Text("選べるリポジトリがありません。").foregroundStyle(.secondary) }
                if !canClonePrivate { Text("公開リポジトリのみ使用できます。").font(.caption) }
            }
            .navigationTitle("リポジトリ").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } } }
            .searchable(text: $query, prompt: "GitHub で検索")
            .autocorrectionDisabled().textInputAutocapitalization(.never)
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
