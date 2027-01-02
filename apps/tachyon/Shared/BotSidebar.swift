import SwiftUI

/// A Bot row is never a session row, even if their server IDs happen to match.
struct BotSidebar: View {
    let library: BotLibrary
    var search = ""

    var body: some View {
        Section {
            ForEach(library.items.filter { search.isEmpty || $0.name.localizedStandardContains(search) }) { bot in
                Label {
                    HStack(spacing: 5) {
                        Text(bot.name).lineLimit(1)
                        Spacer(minLength: 0)
                        if library.unread.contains(bot.id) {
                            Circle().fill(.tint).frame(width: 8, height: 8)
                                .accessibilityLabel("未読あり")
                        }
                    }
                } icon: {
                    let icon = library.icons.value(bot)
                    if icon == .bot { Image(systemName: bot.visibility == "tenant" ? "person.2" : "bubble.left.and.text.bubble.right") }
                    else { Image(systemName: icon.icon).foregroundStyle(icon.color) }
                }
                .tag(ConversationSelection.bot(bot.id))
            }
            if let error = library.error {
                VStack(alignment: .leading, spacing: 6) {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                    Button("読み直す") { Task { await library.refresh() } }
                        .buttonStyle(.borderless)
                }
            }
            if library.items.isEmpty && library.error == nil && library.loaded {
                Button { library.sheet = .create } label: {
                    Label("Bot を作る", systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
            } else if !library.loaded {
                ProgressView().controlSize(.small)
            }
        } header: {
            HStack {
                Text("Bot")
                Spacer()
                Button {
                    library.sheet = .create
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Bot を作る")
                .help("Bot を作る")
            }
        }
    }
}

/// Also reachable with the sidebar hidden and from a compact iPhone detail.
struct BotMenu: View {
    let library: BotLibrary
    /// A Bot was picked, perhaps the one that is open already.
    var picked: () -> Void = {}

    var body: some View {
        Menu {
            Button("Bot を作る", systemImage: "plus") { library.sheet = .create }
            if !library.items.isEmpty {
                Divider()
                ForEach(library.items) { bot in
                    Button {
                        library.open(bot.id)
                        picked()
                    } label: {
                        let unread = library.unread.contains(bot.id)
                        Label(bot.name + (unread ? "（未読）" : ""),
                              systemImage: library.chat?.bot.id == bot.id ? "checkmark" : "bubble.left")
                    }
                }
            }
            Divider()
            Button("一覧を更新", systemImage: "arrow.clockwise") { Task { await library.refresh() } }
        } label: {
            Label("Bot", systemImage: library.unread.isEmpty ? "bubble.left.and.text.bubble.right" : "bell.badge")
        }
        .help("Bot を開く・作る")
        .accessibilityLabel(library.unread.isEmpty ? "Bot" : "Bot、未読あり")
    }
}

private struct BotLibraryModifier: ViewModifier {
    @Bindable var library: BotLibrary
    let models: [ModelInfo]
    @Environment(\.appearsActive) private var active

    private struct RefreshKey: Equatable {
        let scope: ObjectIdentifier
        let active: Bool
    }

    func body(content: Content) -> some View {
        content
            #if os(iOS)
            .fullScreenCover(item: $library.sheet) { sheet in
                switch sheet {
                case .create: MobileBotEditor(library: library, models: models, bot: nil)
                case .edit(let bot): MobileBotEditor(library: library, models: models, bot: bot)
                }
            }
            #else
            .sheet(item: $library.sheet) { sheet in
                switch sheet {
                case .create:
                    BotEditor(library: library, models: models, bot: nil)
                case .edit(let bot):
                    BotEditor(library: library, models: models, bot: bot)
                }
            }
            #endif
            .task(id: RefreshKey(scope: ObjectIdentifier(library), active: active)) {
                guard active || !library.loaded else { return }
                repeat {
                    await library.refresh()
                    guard active else { return }
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                } while !Task.isCancelled
            }
    }
}

extension View {
    func botLibrary(_ library: BotLibrary, models: [ModelInfo]) -> some View {
        modifier(BotLibraryModifier(library: library, models: models))
    }
}

private struct BotEditor: View {
    let library: BotLibrary
    let models: [ModelInfo]
    let bot: BotInfo?
    @State private var draft: BotDraft
    @State private var symbol: BotSymbol?
    @State private var busy = false
    @State private var error: String?
    @State private var deleting = false
    @State private var sharing = false
    @Environment(\.dismiss) private var dismiss

    init(library: BotLibrary, models: [ModelInfo], bot: BotInfo?) {
        self.library = library
        self.models = models
        self.bot = bot
        _draft = State(initialValue: BotDraft(bot))
    }

    private var editable: Bool { bot?.canEdit ?? true }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("アイコン", selection: Binding(
                        get: { symbol ?? bot.map(library.icons.value) ?? .suggested(draft.name) }, set: { symbol = $0 })) {
                        ForEach(BotSymbol.allCases, id: \.self) { Label($0.label, systemImage: $0.icon).tag($0) }
                    }
                    TextField("名前", text: $draft.name)
                    TextField("説明（任意）", text: $draft.description, axis: .vertical)
                        .lineLimit(1...3)
                    Picker("モデル", selection: $draft.model) {
                        Text("Bot の標準モデル").tag("")
                        if !draft.model.isEmpty, !models.contains(where: { $0.id == draft.model }) {
                            Text(draft.model).tag(draft.model)
                        }
                        ForEach(models) { Text($0.name).tag($0.id) }
                    }
                } header: {
                    Text("プロフィール")
                } footer: {
                    if bot == nil {
                        Text("「Tachyon Bot」をひな形にしています。自分の仕事に合わせて名前や指示を変えられます。")
                    }
                }
                Section {
                    TextEditor(text: $draft.instructions)
                        .frame(minHeight: 110)
                        .accessibilityLabel("Bot への指示")
                } header: {
                    Text("Bot への指示")
                }
                Section {
                    Toggle("テナントに共有", isOn: $draft.shared)
                } footer: {
                    Text(draft.shared
                         ? "同じテナントの全員がこの名前と指示を読めます。会話、記憶、予定は人ごとに分かれます。"
                         : "作成者だけがこの Bot を使えます。")
                }
                if let problem = error ?? draft.validationError {
                    Text(problem).foregroundStyle(.red)
                }
                if bot != nil && editable {
                    Button("Bot を削除…", role: .destructive) { deleting = true }
                }
            }
            .formStyle(.grouped)
            .disabled(!editable || busy)
            .navigationTitle(bot == nil ? "Bot を作る" : "Bot の設定")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(editable ? "キャンセル" : "閉じる") { dismiss() }.disabled(busy)
                }
                if editable {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(bot == nil ? "作成" : "保存") {
                            if draft.shared && bot?.visibility != "tenant" { sharing = true }
                            else { submit() }
                        }
                        .disabled(busy || draft.validationError != nil)
                    }
                }
            }
            .confirmationDialog("テナント全員に名前と指示を共有しますか？", isPresented: $sharing, titleVisibility: .visible) {
                Button("共有して保存") { submit() }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("友達登録、自動回答の許可、Mac の登録と待機中の依頼は解除されます。再び非公開にしても復活しません。")
            }
            .confirmationDialog("「\(bot?.name ?? "")」を削除しますか？", isPresented: $deleting, titleVisibility: .visible) {
                Button("削除", role: .destructive) { submit(deleting: true) }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("この Bot は使えなくなり、自動実行も止まります。友達と Mac の登録、待機中の依頼も解除されます。共有している場合はほかの人も使えなくなります。")
            }
        }
        #if os(macOS)
        .frame(width: 490, height: 560)
        #endif
        .interactiveDismissDisabled(busy)
    }

    private func submit(deleting: Bool = false) {
        guard !busy else { return }
        error = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                if deleting, let bot {
                    try await library.delete(bot.id)
                    library.icons.set(nil, for: bot.id)
                } else {
                    try await library.save(draft, editing: bot?.id)
                    if let symbol, let id = bot?.id ?? library.chat?.bot.id { library.icons.set(symbol, for: id) }
                }
            } catch {
                self.error = BotLibrary.message(error)
            }
        }
    }
}
