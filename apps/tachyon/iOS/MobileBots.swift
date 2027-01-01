import SwiftUI

enum BotSymbol: String, CaseIterable {
    case calendar, code, search, pen, support, stack, note, bot

    var icon: String {
        switch self {
        case .calendar: "calendar.badge.checkmark"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .search: "magnifyingglass"
        case .pen: "pencil"
        case .support: "headphones"
        case .stack: "square.3.layers.3d"
        case .note: "note.text"
        case .bot: "bubble.left"
        }
    }

    var label: String {
        switch self {
        case .calendar: "カレンダー"
        case .code: "開発"
        case .search: "検索"
        case .pen: "執筆"
        case .support: "サポート"
        case .stack: "チーム"
        case .note: "ノート"
        case .bot: "Bot"
        }
    }

    var color: Color {
        switch self {
        case .calendar: Self.tint(0x235FD6)
        case .code: Self.tint(0x107559)
        case .search, .note: Self.tint(0x7854CD)
        case .pen: Self.tint(0xB26010)
        case .support: Self.tint(0x116886)
        case .stack: Self.tint(0xC44B54)
        case .bot: .secondary
        }
    }

    private static func tint(_ value: Int) -> Color {
        Color(uiColor: UIColor { traits in
            func channel(_ shift: Int) -> CGFloat {
                let base = CGFloat((value >> shift) & 255) / 255
                return traits.userInterfaceStyle == .dark ? 0.52 + 0.48 * base : base
            }
            return UIColor(red: channel(16), green: channel(8), blue: channel(0), alpha: 1)
        })
    }

    static func suggested(_ title: String) -> Self {
        if title.contains("秘書") || title.contains("予定") { return .calendar }
        if title.contains("開発") || title.contains("コード") { return .code }
        if title.contains("検索") || title.contains("リサーチ") { return .search }
        if title.contains("文章") || title.contains("ライティング") { return .pen }
        if title.contains("ヘルプ") || title.contains("サポート") { return .support }
        if title.contains("チーム") { return .stack }
        if title.contains("議事録") || title.contains("メモ") { return .note }
        return .bot
    }
}

/// The Bot definition API has no avatar field. Store only the chosen glyph
/// under the signed-in account's opaque scope, never the name or instructions.
@Observable @MainActor
final class BotIcons {
    private let key: String?
    private var icons: [String: String]
    var created: String?

    init(scope: String?) {
        key = scope.map { "mobileBotIcons." + $0 }
        icons = key.flatMap { UserDefaults.standard.dictionary(forKey: $0) as? [String: String] } ?? [:]
    }

    func value(_ bot: BotInfo) -> BotSymbol {
        icons[bot.id].flatMap(BotSymbol.init) ?? .suggested(bot.name)
    }

    func set(_ icon: BotSymbol?, for id: String) {
        icons[id] = icon?.rawValue
        if let key { UserDefaults.standard.set(icons, forKey: key) }
    }
}

struct BotAvatar: View {
    let icon: BotSymbol
    var size: CGFloat = 52

    var body: some View {
        Group {
            if icon == .bot { BotGlyph().frame(width: min(size * 0.60, 35), height: min(size * 0.48, 28)) }
            else { Image(systemName: icon.icon).font(.system(size: min(size * 0.47, 26), weight: .medium)) }
        }
        .foregroundStyle(icon.color)
        .frame(width: size, height: size)
        .background(icon.color.opacity(0.12), in: Circle())
        .accessibilityHidden(true)
    }
}

struct MobileBots: View {
    let library: BotLibrary
    let models: [ModelInfo]
    let dictation: Dictation
    let settings: () -> Void
    @State private var icons: BotIcons
    @State private var query = ""
    @FocusState private var searching: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    init(library: BotLibrary, models: [ModelInfo], dictation: Dictation, settings: @escaping () -> Void) {
        self.library = library
        self.models = models
        self.dictation = dictation
        self.settings = settings
        _icons = State(initialValue: BotIcons(scope: library.api.macScope?.storageKey))
    }

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        HomeStack(showsTop: library.chat != nil, back: library.close) { list } top: {
            if let chat = library.chat {
                BotChatView(chat: chat, library: library, dictation: dictation)
                    .id(ObjectIdentifier(chat))
            }
        }
        .botLibrary(library, models: models)
        .environment(icons)
    }

    private var list: some View {
        VStack(spacing: 0) {
            HomeHeader(title: term.isEmpty ? "Bot" : "Botを検索") {
                if !term.isEmpty || searching {
                    HomeButton(title: "検索を閉じる", symbol: "xmark") { query = ""; searching = false }
                } else {
                    HomeButton(title: "設定", symbol: "gearshape", action: settings)
                }
            } trailing: {
                HomeButton(title: "Botを作成", symbol: "plus") { library.sheet = .create }
            }
            HomeSearch(placeholder: "Botを検索", query: $query)
                .focused($searching).homeColumn().padding(.top, 20)
            ScrollView {
                TimelineView(.periodic(from: .now, by: 5)) { _ in
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if let error = library.error {
                            ChatLoadFailure(title: "Bot の一覧を読み込めません", detail: error) {
                                Task { await library.refresh() }
                            }.padding(.vertical, 24)
                        } else if !library.loaded {
                            ProgressView().frame(maxWidth: .infinity).padding(.top, 48)
                        } else if library.items.isEmpty {
                            ContentUnavailableView("Botを作成", systemImage: "bubble.left.and.bubble.right",
                                                   description: Text("よく頼むことや、回答の希望を設定できます。"))
                            HomeAction(title: "Botを作成", symbol: "plus") { library.sheet = .create }
                        }
                        let found = library.items.filter {
                            term.isEmpty || $0.name.localizedStandardContains(term) || $0.description.localizedStandardContains(term)
                        }
                        section("マイBot", bots: found.filter { $0.visibility != "tenant" })
                        section("共有Bot", bots: found.filter { $0.visibility == "tenant" })
                        if !term.isEmpty {
                            BotMessageMatches(library: library, term: term, showEmpty: found.isEmpty).id(term)
                        }
                    }.homeColumn().padding(.bottom, 16)
                }
            }
            .refreshable { await library.refresh() }
            .scrollDismissesKeyboard(.interactively)
        }
        .onChange(of: library.chat == nil) { if library.chat == nil { icons.created = nil } }
    }

    @ViewBuilder private func section(_ title: String, bots: [BotInfo]) -> some View {
        if !bots.isEmpty {
            HStack {
                Text(title).font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if !term.isEmpty { Text("\(bots.count)件").font(.subheadline).foregroundStyle(.secondary) }
            }.padding(.top, 30).padding(.bottom, 6)
            ForEach(bots) { bot in
                let unread = library.unread.contains(bot.id)
                let summary = library.previewLines(for: bot).last { !$0.message.text.isEmpty }?.message.text
                Button { library.open(bot.id) } label: {
                    HStack(spacing: 16) {
                        BotAvatar(icon: icons.value(bot))
                        VStack(alignment: .leading, spacing: 7) {
                            Text(bot.name).font(.headline).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                            Text(summary ?? (bot.description.isEmpty ? "会話を開く" : bot.description))
                                .font(.subheadline).foregroundStyle(HomeStyle.muted).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        }
                        Spacer(minLength: 0)
                        VStack(alignment: .trailing, spacing: 7) {
                            if let date = bot.updatedAt.flatMap(BotClock.date) {
                                Text(Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened) :
                                        date.formatted(.dateTime.month().day()))
                                    .font(.caption).foregroundStyle(unread ? Color.blue : .secondary)
                                    .accessibilityLabel("Bot の更新日 \(date.formatted())")
                            }
                            if library.hasDraft(bot.id) { Text("下書き").font(.caption).foregroundStyle(.orange) }
                            if unread { Circle().fill(.blue).frame(width: 11, height: 11).accessibilityLabel("未読") }
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .padding(.vertical, typeSize.isAccessibilitySize ? 12 : 0)
                    .frame(minHeight: 83).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("Botの設定", systemImage: "slider.horizontal.3") { library.open(bot.id); library.sheet = .edit(bot) }
                }
            }
        }
    }

}

private struct BotMessageMatches: View {
    let library: BotLibrary
    let term: String
    let showEmpty: Bool
    @Environment(\.scenePhase) private var phase
    @State private var snippets: [String: [String]] = [:]
    @State private var problem: String?
    @State private var reading = false
    @State private var expires: ContinuousClock.Instant?

    private var available: [BotInfo] {
        guard phase == .active, library.error == nil, library.api.canPreviewHistory() else { return [] }
        return library.items.filter(\.isPrivateOwner)
    }

    var body: some View {
        let matches = available.compactMap { bot -> (BotInfo, [String])? in
            let previous = library.previewLines(for: bot).reversed().lazy
                .filter { $0.message.text.localizedStandardContains(term) }
                .prefix(3).map { ChatSearch.snippet($0.message.text, matching: term) }
            let lines = snippets[bot.id] ?? Array(previous)
            return lines.isEmpty ? nil : (bot, lines)
        }
        VStack(alignment: .leading, spacing: 0) {
            if !matches.isEmpty {
                Text("会話の中の「\(term)」").font(.subheadline.bold()).padding(.top, 34).padding(.bottom, 14)
                ForEach(matches, id: \.0.id) { bot, lines in
                    ForEach(lines.indices, id: \.self) { index in
                        Button { library.open(bot.id) } label: {
                            HStack(alignment: .top, spacing: 16) {
                                Image(systemName: "bubble.left").foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(bot.name).font(.callout.bold())
                                    Text(lines[index]).font(.subheadline).foregroundStyle(HomeStyle.muted)
                                        .lineLimit(2).multilineTextAlignment(.leading)
                                }
                                Spacer()
                            }.padding(.vertical, 16).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Divider().padding(.leading, 38)
                    }
                }
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(.secondary) }
            if reading { ProgressView("会話を検索中…").padding(.top, 20) }
            else if available.contains(where: { snippets[$0.id] == nil }) {
                Button(snippets.isEmpty ? "マイBotの最近の会話も検索" : "ほかのマイBotも検索", systemImage: "text.magnifyingglass") {
                    reading = true
                }.frame(minHeight: 54).padding(.top, 14)
            } else if matches.isEmpty && showEmpty { ContentUnavailableView.search(text: term) }
        }
        .task(id: reading) {
            guard reading else { return }
            defer { if !Task.isCancelled { reading = false } }
            problem = nil
            for bot in available.filter({ snippets[$0.id] == nil }).prefix(5) {
                do {
                    try Task.checkCancellation()
                    let lines = try await library.searchRecentMessages(bot.id, term: term)
                    guard !Task.isCancelled else { return }
                    if expires == nil { expires = .now.advanced(by: .seconds(60)) }
                    snippets[bot.id] = lines
                } catch {
                    guard !Task.isCancelled else { return }
                    if BotLibrary.accessLost(error) {
                        snippets = [:]
                        library.forgetPreviews()
                    }
                    problem = BotLibrary.message(error)
                    return
                }
            }
        }
        .task(id: expires) {
            guard let expires else { return }
            do { try await Task.sleep(until: expires, clock: .continuous) } catch { return }
            clear()
        }
        .onChange(of: phase) { if phase != .active { clear() } }
        .onChange(of: library.items) {
            let ids = Set(available.map(\.id))
            snippets = snippets.filter { ids.contains($0.key) }
        }
        .onDisappear { clear() }
    }

    private func clear() {
        reading = false
        expires = nil
        problem = nil
        snippets = [:]
    }
}
