import SwiftUI

/// Chat owns the current conversation. Switching tabs never starts a new
/// conversation, stops a running turn or replaces its draft.
struct ChatScreen: View {
    let app: AppState
    @ObservedObject var model: ChatModel
    @ObservedObject var dictation: Dictation
    @Bindable var remote: PiRemoteLibrary
    @State private var workspace: WorkspaceState

    @State private var tab: HomeTab = .chat
    @State private var history = false
    @State private var projectID: String?
    @State private var query = ""
    @State private var showingArchive = false
    /// What to do once the person agrees to stop the running reply.
    @State private var afterStop: (() -> Void)?
    @State private var showTabsInThread = false
    @State private var settings = false
    @State private var modelPicker = false
    @State private var repeatID: UUID?
    @State private var editing: Project?
    @FocusState private var inputFocused: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dynamicTypeSize) private var typeSize

    init(app: AppState, model: ChatModel, dictation: Dictation, remote: PiRemoteLibrary) {
        self.app = app
        self.model = model
        self.dictation = dictation
        self.remote = remote
        _workspace = State(initialValue: WorkspaceState(api: app.api.workspaceCloudAPI()))
    }

    private var thread: Bool {
        model.sessionID != nil || !model.messages.isEmpty || model.currentProject != nil
    }

    private var showsTabs: Bool {
        switch tab {
        case .bot: return model.bots.chat == nil
        case .workspace:
            if case .mac = remote.path.last { return true }
            return remote.path.isEmpty
        case .chat:
            return !inputFocused && (width == .regular || history || !thread || showTabsInThread)
        }
    }

    private func tabContent<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .environment(\.horizontalSizeClass, width)
            .foregroundStyle(HomeStyle.ink)
            .tint(.accentColor)
            .background(HomeStyle.paper.ignoresSafeArea())
            .toolbarVisibility(showsTabs ? .visible : .hidden, for: .tabBar)
    }

    var body: some View {
        TabView(selection: Binding(get: { tab }, set: select)) {
            Tab(value: HomeTab.bot) {
                tabContent {
                    MobileBots(library: model.bots, models: model.models, dictation: dictation) { settings = true }
                }
            } label: {
                // Icons only. The names are for VoiceOver.
                Image(uiImage: tab == .bot ? BotGlyph.selected : BotGlyph.outline).accessibilityLabel("Bot")
            }
            Tab(value: HomeTab.chat) {
                tabContent { chat }
            } label: {
                Image(systemName: "ellipsis.bubble").accessibilityLabel("Chat")
            }
            Tab(value: HomeTab.workspace) {
                tabContent {
                    PiRemoteScreen(library: remote, workspace: workspace, dictation: dictation)
                }
            } label: {
                Image(systemName: "terminal").accessibilityLabel("Workspace")
            }
        }
        // Only the system tab bar stays compact on iPad. Its children receive
        // the actual size class above, retaining the two-column chat.
        .environment(\.horizontalSizeClass, .compact)
        .tint(HomeStyle.ink)
        .fullScreenCover(isPresented: $settings) { SettingsScreen(app: app, model: model) }
        .fullScreenCover(item: $editing) { project in
            ProjectEditor(model: model, project: project) { _ in editing = nil }
        }
        .sheet(isPresented: $modelPicker) { MobileModelPicker(model: model) }
        .onChange(of: remote.presented, initial: true) {
            if remote.presented {
                // A tapped notification can arrive over an editor or a sheet.
                settings = false
                editing = nil
                modelPicker = false
                repeatID = nil
                model.bots.sheet = nil
                model.bots.close()
                inputFocused = false
                dictation.cancel()
                tab = .workspace
            } else if tab == .workspace {
                workspace.pairing = false
                remote.path = []
                remote.follow()
                tab = .chat
            }
        }
        .onChange(of: model.draftID) { dictation.cancel() }
        .task(id: phase == .active) {
            if phase == .active, !remote.presented { await remote.refresh() }
        }
        .task {
            if model.sessionID == nil {
                model.restoreLastConversation()
                showTabsInThread = model.sessionID != nil
            }
            await model.refreshSessions()
            await model.refreshModels()
        }
        .onDisappear { dictation.cancel() }
    }

    private func select(_ next: HomeTab) {
        guard next != tab else {
            if next == .workspace { workspace.filter = nil; remote.path = [] }
            if next == .chat && thread { goBack() }
            return
        }
        inputFocused = false
        dictation.cancel()
        if tab == .bot { model.bots.close() }
        if tab == .workspace {
            remote.presented = false
            remote.path = []
            remote.follow()
        }
        tab = next
        if next == .workspace { remote.presented = true }
    }

    @ViewBuilder private var chat: some View {
        if width == .regular {
            GeometryReader { geometry in
                if geometry.size.width >= 810 {
                    HStack(spacing: 0) {
                        sidebar(split: true).frame(width: min(370, geometry.size.width * 0.36))
                        Divider()
                        conversation(split: true)
                    }
                } else { compactChat }
            }
        } else { compactChat }
    }

    /// The list is under every conversation, so the back button, the edge swipe
    /// and the Chat tab all lead to the same place.
    private var compactChat: some View {
        HomeStack(showsTop: !history, back: goBack) { sidebar(split: false) } top: { conversation(split: false) }
    }

    private func sidebar(split: Bool) -> some View {
        MobileHistory(model: model, paused: !split && !history && model.isRunning, api: app.api, projectID: $projectID, split: split,
                      close: {
                          history = false
                          showTabsInThread = true
                      }, settings: { settings = true }, open: { session in
                          leave(unless: session.id == model.sessionID) {
                              model.open(session.id)
                              history = false
                              showTabsInThread = split
                          }
                      }, resume: { draft in
                          leave {
                              model.startNewChat(resuming: draft)
                              history = false
                              inputFocused = true
                          }
                      }, newChat: { project in
                          leave {
                              query = ""
                              showingArchive = false
                              start(project: project)
                              inputFocused = project != nil
                          }
                      }, query: $query, showingArchive: $showingArchive)
            .equatable()
            .confirmationDialog("生成を停止して移動しますか？", isPresented: Binding(
                get: { afterStop != nil && (split || history) }, set: { if !$0 { afterStop = nil } }
            ), titleVisibility: .visible, presenting: afterStop) { action in
                Button("停止して移動", role: .destructive, action: action)
                Button("キャンセル", role: .cancel) {}
            }
    }

    /// Opening another conversation ends the running reply, so ask first.
    private func leave(unless same: Bool = false, _ action: @escaping () -> Void) {
        if model.isRunning && !same { afterStop = action } else { action() }
    }

    private func start(project: String? = nil) {
        model.startNewChat(in: .some(project))
        history = false
        projectID = project
        showTabsInThread = false
    }

    /// Back to where the conversation was opened: the list, or a project in it.
    /// A running reply goes on.
    private func goBack() {
        inputFocused = false
        dictation.cancel()
        history = true
    }

    private func header(split: Bool) -> some View {
        let project = model.currentProject
        let empty = model.sessionID == nil && model.messages.isEmpty
        let title = empty ? project?.name ?? "Chat" : model.conversationTitle
        let subtitle = empty && project != nil ? "新規チャット" : project?.name
        return HomeHeader(title: title, subtitle: subtitle, openSubtitle: project.map { item in
            { projectID = item.id; history = !split }
        }) {
            if thread && !split {
                HomeButton(title: "チャット一覧に戻る", symbol: "chevron.left", action: goBack)
            } else if !split {
                HomeButton(title: "チャット一覧", symbol: "line.3.horizontal", action: goBack)
            }
        } trailing: {
            if let project, empty {
                HomeButton(title: "プロジェクト設定", symbol: "slider.horizontal.3") { editing = project }
            } else {
                HomeButton(title: "新規チャット", symbol: "square.and.pencil", action: newChat)
                    .keyboardShortcut("n", modifiers: .command)
            }
        }
    }

    private func newChat() {
        inputFocused = false
        dictation.cancel()
        leave { start() }
    }

    private func conversation(split: Bool) -> some View {
        Group {
            ChatTranscript(model: model, focusInput: { inputFocused = true }, canChoose: dictation.phase == .idle,
                           onRepeat: { repeatID = $0.id },
                           dismissInput: { inputFocused = false })
                .safeAreaBar(edge: .top, spacing: 0) { header(split: split).homeTitleBackdrop() }
                .safeAreaBar(edge: .bottom, spacing: 0) { composer }
        }
        .dropDestination(for: URL.self) { urls, _ in model.attach(urls: urls); return true }
        .confirmationDialog("生成を停止して新規チャットを始めますか？", isPresented: Binding(
            get: { afterStop != nil && !split && !history }, set: { if !$0 { afterStop = nil } }
        ), titleVisibility: .visible, presenting: afterStop) { action in
            Button("停止して始める", role: .destructive, action: action)
            Button("キャンセル", role: .cancel) {}
        }
        .confirmationDialog("同じ質問をもう一度送信しますか？", isPresented: Binding(
            get: { repeatID != nil }, set: { if !$0 { repeatID = nil } }
        ), titleVisibility: .visible, presenting: repeatID) { id in
            if let question = model.transcript.request(for: id), question.files.count == question.attachments.count {
                Button("もう一度送信") { model.repeatRequest(for: id) }
            }
            Button("キャンセル", role: .cancel) {}
        } message: { id in
            if let question = model.transcript.request(for: id), question.files.count == question.attachments.count {
                Text(question.text)
            } else { Text("元の質問や添付を取得できません。") }
        }
    }

    private var composer: some View {
        let showAction = model.isRunning || model.canSend
        return VStack(alignment: .leading, spacing: 0) {
            if !model.attachments.isEmpty || model.attachmentError != nil {
                AttachmentChips(model: model).padding(.horizontal, 12).padding(.top, 10)
            }
            HomeDictationStatus(dictation: dictation)
            HomeComposerRows(focused: inputFocused, twoActions: showAction) {
                if dictation.phase == .idle {
                    TextField("メッセージを入力", text: $model.draft, prompt: ChatLayout.placeholder, axis: .vertical)
                        .lineLimit(1...(inputFocused ? (height == .compact ? 2 : typeSize.isAccessibilitySize ? 3 : 6) : 1))
                        .focused($inputFocused)
                }
            } controls: {
                AttachmentButton(model: model, starter: { item in
                    model.draft = item.inserting(into: model.draft)
                    inputFocused = true
                })
                if inputFocused {
                    Button { inputFocused = false; modelPicker = true } label: {
                        HomeChoice(title: model.selectedModelName.mobileModelName)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("モデルを選択")
                    .accessibilityValue(model.selectedModelName)
                    effort
                }
                Spacer(minLength: 0)
                HomeMicrophone(dictation: dictation, text: $model.draft) { inputFocused = false }
                    .disabled(model.isRunning)
                if showAction { send }
            }
        }
        .homeSurface()
        .homeColumn(inset: 20)
        .padding(.top, 8)
        .padding(.bottom, showsTabs ? 8 : 6)
    }

    private var effort: some View {
        Menu {
            if model.effortApplies {
                Picker("思考量", selection: $model.effort) {
                    ForEach(ReasoningEffort.allCases, id: \.self) { choice in
                        Text(choice == .standard ? "Auto" : choice.title).tag(choice)
                    }
                }
            } else {
                Text("このモデルの思考量は自動です。")
                Button("モデルを変更") { modelPicker = true }
            }
        } label: {
            HomeChoice(title: !model.effortApplies || model.effort == .standard ? "Auto" : model.effort.title, filled: false)
        }
        .accessibilityLabel("思考量")
    }

    @ViewBuilder private var send: some View {
        if model.isRunning {
            PiRemoteRoundButton(symbol: "stop.fill", title: model.sending ? "送信を中止" : "生成を停止",
                                color: HomeStyle.ink, enabled: true, action: model.stop)
        } else {
            PiRemoteRoundButton(symbol: "arrow.up", title: "送信", color: HomeStyle.ink,
                                enabled: dictation.phase == .idle) {
                model.send()
                inputFocused = false
                showTabsInThread = false
            }.keyboardShortcut(.return, modifiers: .command)
        }
    }
}
