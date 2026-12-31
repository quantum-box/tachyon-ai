import SwiftUI

/// The chat before its first message. Sending it starts the conversation on the
/// Mac, in the folder and with the model and mode chosen around the message field.
struct PiRemoteNewSessionScreen: View {
    let library: PiRemoteLibrary
    let connection: PiRemoteConnection
    @State private var chosen: PiRemoteFolder?
    /// Nil for the default of the folder.
    @State private var model: PiRemoteModel?
    @State private var mode = PiRemoteMode.ai
    /// Asking takes the Mac a while, so each folder is asked once.
    @State private var asked: [String: Task<PiRemoteModels, Error>] = [:]
    /// The default model by folder, if the Mac told it.
    @State private var defaults: [String: PiRemoteModel] = [:]
    @State private var sheet: Sheet?
    @State private var sending: String?
    @State private var notice: String?
    @FocusState private var focused: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    private enum Sheet: String, Identifiable {
        case folders, models
        var id: String { rawValue }
    }

    private struct Place: Equatable {
        let folder: String?
        let ready: Bool
    }

    private static let updateNeeded = "始める前に選ぶには、Mac の pi-remote を更新して再接続してください。始めたあとは、いまのままでも変更できます。"

    private var draft: Binding<String> {
        Binding(get: { connection.drafts[PiRemoteConnection.newDraft] ?? "" },
                set: { connection.drafts[PiRemoteConnection.newDraft] = $0 })
    }
    private var trimmed: String { draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The one used last, until another is chosen.
    private var folder: PiRemoteFolder? {
        if let chosen, connection.folders.contains(chosen) { return chosen }
        let last = connection.sessions?.max { $0.updatedAt < $1.updatedAt }?.folder
        return connection.folders.first { $0.path == last } ?? connection.folders.first
    }

    private var shownModel: PiRemoteModel? { model ?? folder.flatMap { defaults[$0.path] } }

    private var canSend: Bool {
        sending == nil && folder != nil && !trimmed.isEmpty && connection.online && connection.supportsAIReview
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { focused = false }
            .background { ChatBackdrop() }
            .safeAreaInset(edge: .top, spacing: 0) { place }
            .safeAreaInset(edge: .bottom, spacing: 0) { bottom }
            .navigationTitle("新しい会話")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(sending != nil)
            .sheet(item: $sheet, onDismiss: { focused = true }) { sheet in
                switch sheet {
                case .folders:
                    PiRemoteFolderPicker(folders: connection.folders, selected: folder) { picked in
                        // Each folder has its own models and default.
                        if picked != folder { model = nil }
                        chosen = picked
                    }
                case .models:
                    if let folder {
                        PiRemoteModelPicker(current: model, load: { try await models(in: folder) }, choose: { model = $0 })
                    }
                }
            }
            .task(id: Place(folder: folder?.path, ready: connection.online && connection.supportsModelChoice)) {
                // So that the picker opens at once. It tells what went wrong.
                guard connection.online, connection.supportsModelChoice, let folder else { return }
                _ = try? await models(in: folder)
            }
            .onAppear { focused = true }
    }

    private func models(in folder: PiRemoteFolder) async throws -> PiRemoteModels {
        let task = asked[folder.path] ?? Task { try await connection.models(folder: folder.path) }
        asked[folder.path] = task
        let models: PiRemoteModels
        do { models = try await task.value } catch {
            if asked[folder.path] == task { asked[folder.path] = nil }
            throw error
        }
        // A list with gaps may be whole the next time.
        if models.otherUnavailable == true { asked[folder.path] = nil }
        if let current = models.current {
            defaults[folder.path] = models.models.first { $0.same(as: current) } ?? current
        }
        return models
    }

    private var place: some View {
        HStack {
            Label(connection.mac.label, systemImage: "laptopcomputer").font(.footnote.weight(.semibold))
            Spacer(minLength: 8)
            if let power = connection.power { PiRemoteBattery(power: power).font(.footnote) }
        }
        .frame(maxWidth: ChatLayout.columnWidth, alignment: .leading)
        .padding(.horizontal, ChatLayout.inset + 4)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var content: some View {
        if let sending {
            ScrollView {
                VStack(alignment: .trailing, spacing: 4) {
                    MessageRow(message: ChatMessage(role: .user, text: sending), isStreaming: false, onOption: nil)
                        .opacity(0.6)
                    Text("Mac で始めています…").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: ChatLayout.columnWidth)
                .padding(.horizontal, ChatLayout.inset + 4)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
            }
        } else {
            VStack(spacing: 12) {
                ChatMark(size: typeSize.isAccessibilitySize ? 40 : 56)
                Text("何を頼みますか？").font(.title3.weight(.semibold))
            }
            .padding(24)
        }
    }

    private var bottom: some View {
        VStack(spacing: 6) {
            Group {
                if !connection.online { PiRemoteStatus(connection: connection) }
                else if !connection.supportsAIReview { PiRemoteUpdateNeeded() }
                if let notice { ComposerNotice(text: notice) { self.notice = nil } }
                folderButton
            }
            .frame(maxWidth: ChatLayout.columnWidth, alignment: .leading)
            .padding(.horizontal, ChatLayout.inset)
            composer
        }
        .padding(.top, 6)
        .disabled(sending != nil)
    }

    private var folderButton: some View {
        Button { sheet = .folders } label: {
            PiRemoteChip(symbol: "folder.fill", title: folder.map(Self.name) ?? "選べるフォルダがありません", fixed: false)
        }
        .buttonStyle(.plain)
        .disabled(connection.folders.count < 2)
        .accessibilityLabel("フォルダ: \(folder.map(Self.name) ?? "なし")")
        .accessibilityHint("作業するフォルダを選びます")
    }

    private static func name(_ folder: PiRemoteFolder) -> String {
        folder.shortPath == "~" ? "ホームフォルダ" : PiRemoteText.line(folder.name)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("メッセージ", text: draft,
                      prompt: Text("pi に頼む").foregroundColor(.primary.opacity(0.56)), axis: .vertical)
                .lineLimit(1...(typeSize.isAccessibilitySize ? 3 : 6))
                .focused($focused)
                .padding(.horizontal, 6)
                .padding(.top, 4)
            HStack(spacing: 8) {
                if connection.supportsModeChoice {
                    PiRemoteModeMenu(mode: mode, modes: connection.modes, choose: select)
                } else {
                    Button { notice = Self.updateNeeded } label: { PiRemoteChip(symbol: mode.symbol, title: mode.title) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("モード: \(mode.title)")
                }
                Button {
                    if connection.supportsModelChoice { sheet = .models } else { notice = Self.updateNeeded }
                } label: {
                    PiRemoteChip(symbol: "cpu", title: shownModel.map { $0.name ?? $0.id } ?? "モデル", fixed: false)
                }
                .buttonStyle(.plain)
                .disabled(folder == nil)
                .accessibilityLabel("モデル: \(shownModel.map { $0.name ?? $0.id } ?? "Mac の設定")")
                Spacer(minLength: 0)
                PiRemoteRoundButton(symbol: "arrow.up", title: "送信", enabled: canSend, action: send)
                    .keyboardShortcut(.return, modifiers: .command)
            }
            .disabled(!connection.online)
        }
        .modifier(ComposerPanel(focused: focused))
    }

    private func select(_ choice: PiRemoteMode) {
        guard choice != mode else { return }
        notice = nil
        // AI review is what every conversation starts with, so only this one takes the owner.
        guard choice == .auto else { return mode = choice }
        Task {
            if await verified(fresh: true) != nil { mode = .auto }
        }
    }

    private func verified(fresh: Bool) async -> ContinuousClock.Instant? {
        do {
            return try await library.verifier.verify(fresh: fresh)
        } catch PiRemoteVerifier.Failure.noPasscode {
            notice = PiRemoteVerifier.needsPasscode
        } catch {}
        return nil
    }

    private func send() {
        guard canSend, let folder else { return }
        let text = trimmed
        let (model, mode) = (model, mode)
        chosen = folder
        notice = nil
        focused = false
        sending = text
        Task {
            defer { sending = nil }
            var verifiedUntil: ContinuousClock.Instant?
            if mode == .auto {
                verifiedUntil = await verified(fresh: false)
                guard verifiedUntil != nil else { return }
            }
            do {
                let id = try await connection.create(folder: folder.path, text: text, model: model, mode: mode,
                                                     verifiedUntil: verifiedUntil)
                connection.drafts[PiRemoteConnection.newDraft] = nil
                // The person may have opened something else from a notice.
                guard library.connection === connection, library.path.last == .new else { return }
                // The same chat goes on, so nothing should slide.
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) { library.path = [.mac(connection.mac.id), .session(id)] }
            } catch PiRemoteFailure.ended {
                return
            } catch PiRemoteFailure.uncertain {
                notice = "会話が始まったか確認できませんでした。前の画面に戻り、一覧に増えていないか確かめてください。"
            } catch {
                notice = PiRemoteFailure.text(error)
            }
        }
    }
}
