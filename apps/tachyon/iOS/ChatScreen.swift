import SwiftUI

/// On iPhone the list and detail are stacked. On iPad they sit side by side.
struct ChatScreen: View {
    let app: AppState
    @ObservedObject var model: ChatModel
    @ObservedObject var dictation: Dictation
    @Bindable var remote: PiRemoteLibrary

    @State private var column = NavigationSplitViewColumn.detail
    private enum Sheet: String, Identifiable {
        case settings, models
        var id: String { rawValue }
    }

    @State private var sheet: Sheet?
    @State private var visibility = NavigationSplitViewVisibility.automatic
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @FocusState private var inputFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $column) {
            sidebar
        } detail: {
            if let selected = model.bots.chat {
                BotChatView(chat: selected, library: model.bots)
                    .id(ObjectIdentifier(selected))
                    .background { ChatBackdrop() }
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            BotMenu(library: model.bots)
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(action: startNewChat) { Label("新規チャット", systemImage: "square.and.pencil") }
                                .keyboardShortcut("n", modifiers: .command)
                        }
                    }
            } else {
                conversation
            }
        }
        .botLibrary(model.bots, models: model.models)
        .onChange(of: model.bots.chat?.bot.id) {
            if model.bots.chat != nil { column = .detail }
        }
        .sheet(item: $sheet) { route in
            switch route {
            case .settings:
                SettingsScreen(app: app, model: model)
            case .models:
                NavigationStack {
                    Form { ModelsPane(model: model) }
                        .navigationTitle("モデル")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完了") { sheet = nil }
                            }
                        }
                        .task { await model.refreshModels() }
                }
            }
        }
        // A tapped notification opens the Mac, also over a sheet.
        .onChange(of: remote.presented) { if remote.presented { sheet = nil } }
        .fullScreenCover(isPresented: $remote.presented) { PiRemoteScreen(library: remote) }
        .task(id: phase == .active) {
            if phase == .active { await remote.refresh() }
        }
        .task {
            model.restoreLastConversation()
            await model.refreshSessions()
            await model.refreshModels()
        }
    }

    private func startNewChat() {
        model.startNewChat()
        column = .detail
    }

    private var sidebar: some View {
        ConversationHistory(model: model, open: { destination in
            model.select(destination)
            column = .detail
        }, resume: { draft in
            model.startNewChat(resuming: draft)
            column = .detail
        }, openMacs: remote.available ? { remote.presented = true } : nil) { _ in
            EmptyView()
        }
        .navigationTitle("チャット履歴")
        .background { ChatBackdrop() }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    sheet = .settings
                } label: {
                    Label("設定", systemImage: "gearshape")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: startNewChat) {
                    Label("新規チャット", systemImage: "square.and.pencil")
                }
            }
        }
    }

    private var conversation: some View {
        ChatTranscript(model: model, focusInput: { inputFocused = true }, canChoose: dictation.phase == .idle)
            .safeAreaInset(edge: .bottom, spacing: 0) { composer }
            .navigationTitle(model.conversationTitle)
            .onChange(of: model.draftID) { dictation.cancel() }
            .onDisappear { dictation.cancel() }
            .dropDestination(for: URL.self) { urls, _ in
                model.attach(urls: urls)
                return true
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    BotMenu(library: model.bots)
                }
                // In split view these actions already live above the history.
                if horizontalSizeClass == .compact || visibility == .detailOnly {
                    ToolbarItem(placement: .topBarTrailing) {
                        if model.sessionID == nil && model.messages.isEmpty {
                            Button { sheet = .settings } label: {
                                Label("設定", systemImage: "gearshape")
                            }
                        } else {
                            Button(action: startNewChat) {
                                Label("新規チャット", systemImage: "square.and.pencil")
                            }
                            .keyboardShortcut("n", modifiers: .command)
                        }
                    }
                }
            }
    }

    private var composer: some View {
        ChatComposer(model: model, focused: inputFocused) {
            if let error = dictation.error {
                ComposerNotice(text: error) { dictation.error = nil }
            }
            if dictation.phase != .idle {
                dictationStatus
            } else {
                TextField("メッセージを入力", text: $model.draft, prompt: ChatLayout.placeholder, axis: .vertical)
                    .lineLimit(1...(verticalSizeClass == .compact ? 2 : typeSize.isAccessibilitySize ? 3 : 6))
                    .focused($inputFocused)
            }
        } controls: {
            ModelControl(model: model) {
                inputFocused = false
                sheet = .models
            }
            Spacer(minLength: 0)
            microphoneButton
            SendButton(model: model, inputReady: dictation.phase == .idle) {
                inputFocused = false
            }
            .keyboardShortcut(model.isRunning ? nil : KeyboardShortcut(.return, modifiers: .command))
        }
    }

    private var dictationStatus: some View {
        HStack(spacing: 10) {
            if dictation.phase == .recording {
                Image(systemName: "waveform")
                    .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !reduceMotion)
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(dictation.partial.isEmpty
                ? (dictation.phase == .recording ? "聞いています…" : "文字起こし中…")
                : dictation.partial)
                .lineLimit(3)
                .truncationMode(.head)
                .foregroundStyle(dictation.partial.isEmpty ? .secondary : .primary)
            Spacer(minLength: 0)
            Button { dictation.cancel() } label: {
                Image(systemName: "xmark")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("音声入力を取り消す")
        }
        .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
    }

    private var microphoneButton: some View {
        Button {
            inputFocused = false
            dictation.toggle { text in
                model.draft += model.draft.isEmpty || model.draft.hasSuffix(" ") || model.draft.hasSuffix("\n")
                    ? text : " " + text
            }
        } label: {
            Image(systemName: dictation.phase == .recording ? "stop.fill" : "mic.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(dictation.phase == .recording ? Color.white : Color.primary)
                .frame(width: ChatLayout.target, height: ChatLayout.target)
                .background(
                    dictation.phase == .recording ? AnyShapeStyle(Color.red) : AnyShapeStyle(.quaternary),
                    in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(dictation.phase == .transcribing || model.isRunning)
        .accessibilityLabel(dictation.phase == .recording ? "音声入力を終了" : "音声入力")
    }
}
