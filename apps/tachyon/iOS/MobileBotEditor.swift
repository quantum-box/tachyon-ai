import SwiftUI

struct MobileBotEditor: View {
    let library: BotLibrary
    let models: [ModelInfo]
    let bot: BotInfo?
    @State private var draft: BotDraft
    @State private var symbol: BotSymbol?
    @State private var editingProfile = false
    @State private var modelPicker = false
    @State private var busy = false
    @State private var error: String?
    @State private var deleting = false
    @State private var sharing = false
    @State private var page: BotPageRoute?
    @Environment(BotIcons.self) private var icons
    @Environment(\.dismiss) private var dismiss

    init(library: BotLibrary, models: [ModelInfo], bot: BotInfo?) {
        self.library = library
        self.models = models
        self.bot = bot
        var draft = BotDraft(bot)
        if bot == nil { draft.name = ""; draft.description = ""; draft.instructions = "" }
        _draft = State(initialValue: draft)
    }

    private var current: BotInfo? { library.items.first { $0.id == bot?.id } }
    private var editable: Bool { bot == nil || current?.canEdit == true }
    private var icon: BotSymbol { symbol ?? bot.map(icons.value) ?? .suggested(draft.name) }
    private var chat: BotChat? { library.chat?.bot.id == bot?.id ? library.chat : nil }
    private var modelName: String {
        if draft.model.isEmpty { return "既定のモデル" }
        return models.first { $0.id == draft.model }?.name.mobileModelName ?? draft.model
    }

    var body: some View {
        VStack(spacing: 0) {
            HomeHeader(title: bot == nil ? "Botを作成" : "Botの設定") {
                HomeButton(title: "閉じる", symbol: "xmark") { dismiss() }
            } trailing: {
                if bot != nil && editable {
                    PiRemoteRoundButton(symbol: "checkmark", title: "保存", color: HomeStyle.ink,
                                        enabled: draft.validationError == nil, action: save)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    profile.disabled(!editable)
                    fields.disabled(!editable)
                    if let chat { interactions(chat) }
                    visibility.disabled(!editable)
                    if let problem = error ?? (draft.name.isEmpty ? nil : draft.validationError) {
                        Text(problem).font(.footnote).foregroundStyle(.red).padding(.vertical, 12)
                    }
                    if bot != nil && editable {
                        Button("Botを削除", role: .destructive) { deleting = true }.foregroundStyle(.red)
                            .frame(minHeight: 44).padding(.top, 26)
                    }
                }.homeColumn().padding(.bottom, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            if bot == nil {
                HomeAction(title: "Botを作成", busy: busy, action: save)
                    .disabled(draft.validationError != nil)
                    .homeColumn().padding(.vertical, 14)
            }
        }
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .sheet(isPresented: $modelPicker) {
            ModelChoices(models: models, selected: draft.model, choose: { draft.model = $0 }, allowDefault: true)
        }
        .fullScreenCover(item: $page) { route in
            if let chat {
                BotPageScreen(chat: chat, library: library, route: route) {
                    page = nil
                    library.sheet = nil
                }
            }
        }
        .onChange(of: current) { if bot != nil && current == nil { dismiss() } }
        .confirmationDialog("テナント全員に名前と指示を共有しますか？", isPresented: $sharing, titleVisibility: .visible) {
            Button("共有して保存") { submit() }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("友達登録、自動回答の許可、Mac の登録と待機中の依頼は解除されます。再び非公開にしても復活しません。")
        }
        .confirmationDialog("「\(bot?.name ?? "")」を削除しますか？", isPresented: $deleting, titleVisibility: .visible) {
            Button("削除", role: .destructive) { submit(delete: true) }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("自動実行が止まり、友達と Mac の登録、待機中の依頼も解除されます。共有中の人も使えなくなります。")
        }
    }

    private var profile: some View {
        VStack(spacing: 16) {
            HStack(spacing: 18) {
                Menu {
                    ForEach(BotSymbol.allCases, id: \.self) { item in
                        Button(item.label, systemImage: item.icon) { symbol = item }
                    }
                } label: {
                    BotAvatar(icon: icon, size: bot == nil ? 80 : 68)
                        .overlay(alignment: .bottomTrailing) {
                            if bot == nil {
                                Image(systemName: "plus").font(.caption.bold()).foregroundStyle(HomeStyle.paper)
                                    .frame(width: 26, height: 26).background(HomeStyle.ink, in: Circle())
                            }
                        }
                }.accessibilityLabel("アイコンを変更")
                if bot != nil {
                    Button { editingProfile.toggle() } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(draft.name.isEmpty ? "名前" : draft.name).font(.title3.bold())
                            Text(draft.description.isEmpty ? "説明を追加" : draft.description)
                                .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain).accessibilityHint("名前と説明を編集します")
                }
            }.frame(maxWidth: .infinity)
            if bot == nil || editingProfile {
                VStack(alignment: .leading, spacing: 12) {
                    Text("名前").font(.subheadline.bold()).padding(.top, 14)
                    TextField("Botの名前", text: $draft.name).padding(16).background(HomeStyle.panel, in: .rect(cornerRadius: 16))
                    Text("説明").font(.subheadline.bold()).padding(.top, 14)
                    TextField("このBotの役割", text: $draft.description, axis: .vertical)
                        .lineLimit(1...4).padding(16).background(HomeStyle.panel, in: .rect(cornerRadius: 16))
                }
            }
        }.padding(.top, 34)
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Botへの指示").font(.subheadline.bold()).padding(.top, 30)
            TextField("回答の仕方や注意点", text: $draft.instructions, axis: .vertical)
                .lineSpacing(6).lineLimit(3...10)
                .frame(maxWidth: .infinity, minHeight: bot == nil ? 100 : 74, alignment: .topLeading)
                .padding(16).background(HomeStyle.panel, in: .rect(cornerRadius: 16))
            Button { modelPicker = true } label: {
                HomeRow(symbol: "sparkle", title: "モデル", detail: modelName, chevron: editable)
            }.buttonStyle(.plain)
        }
    }

    private func interactions(_ chat: BotChat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("このBotとのやり取り").font(.subheadline.bold()).padding(.top, 34).padding(.bottom, 12)
            Button { page = .schedule } label: {
                let count = chat.triggers.map { $0.followUps.count + ($0.schedule == nil ? 0 : 1) }
                HomeRow(symbol: "clock", title: "予定と自動実行", detail: count.map { "\($0)件" })
            }
            Divider().padding(.leading, 44)
            Button { page = .memory } label: { HomeRow(symbol: "book", title: "覚えていること") }
            Divider().padding(.leading, 44)
            Button { page = .connections } label: { HomeRow(symbol: "link", title: "外部接続") }
        }
        .buttonStyle(.plain)
    }

    private var visibility: some View {
        VStack(alignment: .leading, spacing: 6) {
            if bot != nil { Text("公開範囲").font(.subheadline.bold()).padding(.top, 32).padding(.bottom, 8) }
            else { Divider().padding(.leading, 44) }
            Toggle(isOn: $draft.shared) {
                Label("テナントに共有", systemImage: "person")
            }.frame(minHeight: 48)
            Text(draft.shared ? "同じテナントの全員がこの名前と指示を読めます。会話、記憶、予定は人ごとに分かれます。"
                 : "作成者だけがこのBotを使えます。")
                .font(.footnote).lineSpacing(4).foregroundStyle(.secondary)
        }
    }

    private func save() {
        if draft.shared && current?.visibility != "tenant" { sharing = true } else { submit() }
    }

    private func submit(delete: Bool = false) {
        guard !busy, editable, delete || draft.validationError == nil else { return }
        busy = true
        error = nil
        let chosen = icon
        Task {
            defer { busy = false }
            do {
                if delete, let bot {
                    try await library.delete(bot.id)
                    icons.set(nil, for: bot.id)
                } else {
                    try await library.save(draft, editing: bot?.id)
                    if let id = bot?.id ?? library.chat?.bot.id {
                        icons.set(chosen, for: id)
                        if bot == nil { icons.created = id }
                    }
                }
            } catch { self.error = BotLibrary.message(error) }
        }
    }
}

enum BotPageRoute: String, Identifiable {
    case schedule, memory, connections
    var id: String { rawValue }
}

struct BotPageScreen: View {
    let chat: BotChat
    let library: BotLibrary
    @State var route: BotPageRoute
    let openChat: () -> Void

    var body: some View {
        switch route {
        case .schedule: MobileBotSchedule(chat: chat, openChat: openChat)
        case .memory: MobileBotMemories(chat: chat, openChat: openChat)
        case .connections: MobileBotConnections(chat: chat) { route = .schedule }
        }
    }
}
