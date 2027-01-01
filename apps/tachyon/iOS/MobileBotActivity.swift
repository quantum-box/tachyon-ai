import SwiftUI

private struct BotPageHeader: View {
    let title: String
    let chat: BotChat
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HomeHeader(title: title, subtitle: chat.bot.name) {
            HomeButton(title: "戻る", symbol: "chevron.left") { dismiss() }
        } trailing: { EmptyView() }
    }
}

private struct OpenBotChat: View {
    let chat: BotChat
    let action: () -> Void

    var body: some View {
        HomeAction(title: "\(chat.bot.name)との会話を開く", symbol: "bubble.left",
                   color: HomeStyle.fill, foreground: HomeStyle.ink, action: action)
            .homeColumn().padding(.vertical, 12)
    }
}

struct MobileBotSchedule: View {
    let chat: BotChat
    let openChat: () -> Void
    @State private var editor = false
    @State private var advanced = false
    @State private var confirm: BotChange?
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            BotPageHeader(title: "予定と自動実行", chat: chat)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let problem = problem ?? chat.triggerError {
                        ChatLoadFailure(title: "予定を取得できません", detail: problem) {
                            self.problem = nil
                            Task { await chat.readTriggers() }
                        }
                    }
                    if let triggers = chat.triggers { settings(triggers) }
                    else if chat.triggerError == nil { ProgressView() }
                }.homeColumn().padding(.vertical, 30)
            }
            .refreshable { await chat.readTriggers() }
            OpenBotChat(chat: chat, action: openChat)
        }
        .disabled(chat.changing)
        .task { await chat.readTriggers() }
        .homeSwipeBack(openChat)
        .sheet(isPresented: $editor) {
            if let triggers = chat.triggers { BotScheduleEditor(chat: chat, triggers: triggers) }
        }
        .sheet(isPresented: $advanced) { BotActivityView(chat: chat) }
        .confirmationDialog("設定を変更しますか？", isPresented: Binding(
            get: { confirm != nil }, set: { if !$0 { confirm = nil } }
        ), titleVisibility: .visible, presenting: confirm) { change in
            switch change {
            case .pause: Button("一時停止") { apply(change) }
            case .mail: Button("有効にする") { apply(change) }
            default: Button("予定を取り消す", role: .destructive) { apply(change) }
            }
            Button("戻る", role: .cancel) {}
        } message: { change in
            switch change {
            case .pause: Text("すべての自動実行を一時停止します。保留中のお知らせと停止中の予定は再開しても届きません。")
            case .mail: Text("受信連携で許可したメールを Bot が読み、必要なときにこの会話で知らせます。モデルの利用料がかかります。")
            default: Text("この会話の予定から削除されます。")
            }
        }
    }

    @ViewBuilder private func settings(_ triggers: BotTriggers) -> some View {
        let upcoming = triggers.followUps.sorted {
            (BotClock.date($0.dueAt) ?? .distantFuture) < (BotClock.date($1.dueAt) ?? .distantFuture)
        }
        if !upcoming.isEmpty {
            Text("次のお知らせ").font(.subheadline.bold())
            ForEach(upcoming) { item in
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        if let date = BotClock.date(item.dueAt) {
                            Text(Calendar.current.isDateInToday(date) ? "今日" : date.formatted(.dateTime.month().day()))
                                .font(.subheadline.bold()).foregroundStyle(.blue)
                        }
                        Spacer()
                        WorkStatus(title: triggers.paused ? "停止中" : "1回のみ", active: !triggers.paused)
                        Menu { Button("取り消す", role: .destructive) { confirm = .cancelFollowUp(item.id) } } label: {
                            Image(systemName: "ellipsis").frame(width: 28, height: 28)
                        }.accessibilityLabel("お知らせの管理")
                    }
                    Text(BotClock.date(item.dueAt)?.formatted(date: .omitted, time: .shortened) ?? item.dueAt)
                        .font(.largeTitle.bold()).foregroundStyle(.blue)
                    Text(item.reason).font(.callout.weight(.medium))
                }
                .padding(20).background(.blue.opacity(0.06), in: .rect(cornerRadius: 22))
            }
        }
        Text("定期予定").font(.subheadline.bold()).padding(.top, upcoming.isEmpty ? 0 : 24)
        if let schedule = triggers.schedule {
            HStack(spacing: 14) {
                BotAvatar(icon: .calendar, size: 46)
                VStack(alignment: .leading, spacing: 6) {
                    Text(schedule.task).font(.callout.bold())
                    Text(BotScheduleDraft(schedule: schedule).label + " · " + schedule.timezone)
                        .font(.subheadline).foregroundStyle(.secondary)
                    if let next = schedule.nextAt {
                        Text("次回は \(BotClock.display(next)) です。").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                Menu {
                    if triggers.scheduleAvailable { Button("予定を編集") { editor = true } }
                    Button("予定を取り消す", role: .destructive) { confirm = .clearSchedule }
                } label: { HomeIcon(symbol: "ellipsis", surrounded: false) }
                    .accessibilityLabel("定期予定の管理")
            }
        } else if triggers.scheduleAvailable {
            Button("定期予定を追加", systemImage: "plus") { editor = true }.frame(minHeight: 44)
        }
        if !triggers.scheduleAvailable { Text("この環境では定期予定を利用できません。").font(.footnote) }
        Divider()
        Text("自動実行").font(.subheadline.bold()).padding(.top, 18)
        if triggers.hasActivity || triggers.paused {
            Toggle(isOn: Binding(get: { !triggers.paused }, set: { enabled in
                if enabled { apply(.pause(false)) } else { confirm = .pause(true) }
            })) { Label("自動実行を有効にする", systemImage: "bell") }
            Divider().padding(.leading, 44)
        }
        Toggle(isOn: Binding(get: { triggers.mailEnabled }, set: { on in
            if on { confirm = .mail(true) } else { apply(.mail(false)) }
        })) { Label("Gmailの新着を確認", systemImage: "envelope") }
            .disabled(!triggers.canCheckMail && !triggers.mailEnabled)
        Text("アプリを閉じても予定は実行されます。お知らせはこの会話に届きます。自動実行にもモデルの利用料がかかります。")
            .font(.footnote).foregroundStyle(.secondary).lineSpacing(5)
        Button { advanced = true } label: { HomeRow(symbol: "slider.horizontal.3", title: "Gmailの許可と詳細設定") }
            .buttonStyle(.plain)
    }

    private func apply(_ change: BotChange) {
        problem = nil
        Task {
            do { try await chat.change(change) }
            catch { problem = BotLibrary.message(error) }
        }
    }
}

struct MobileBotMemories: View {
    let chat: BotChat
    let openChat: () -> Void
    @State private var memories: [BotMemory]?
    @State private var deleting: BotMemory?
    @State private var busy = false
    @State private var problem: String?
    @State private var revision = 0

    var body: some View {
        VStack(spacing: 0) {
            BotPageHeader(title: "覚えていること", chat: chat)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    Text("このBotがあなたとの会話で使う情報です。\nここから削除しても、会話の履歴は残ります。")
                        .font(.subheadline).lineSpacing(6).foregroundStyle(.secondary).padding(.bottom, 16)
                    if let problem {
                        ChatLoadFailure(title: "記憶を確認できません", detail: problem) { Task { await load() } }
                    }
                    if let memories {
                        ForEach(memories) { item in
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text(item.text).textSelection(.enabled).lineSpacing(6)
                                    if let date = item.createdAt.flatMap(BotClock.date) {
                                        Text("保存日  \(date.formatted(.dateTime.year().month().day()))")
                                            .font(.footnote).foregroundStyle(.secondary)
                                    }
                                }.padding(.top, 8)
                                Spacer()
                                HomeButton(title: "この記憶を削除", symbol: "trash", surrounded: false) { deleting = item }
                                    .foregroundStyle(.secondary)
                            }
                            Divider()
                        }
                    } else if problem == nil { ProgressView() }
                    Text("新しい情報は、会話で「覚えておいて」と頼めます。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .homeColumn().padding(.vertical, 36)
            }.refreshable { await load() }
            OpenBotChat(chat: chat, action: openChat)
        }
        .homeSwipeBack(openChat)
        .disabled(busy)
        .task { await load() }
        .confirmationDialog("この記憶を忘れさせますか？", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { memory in
            Button("忘れる", role: .destructive) {
                revision += 1
                busy = true
                Task {
                    defer { busy = false }
                    do {
                        try await chat.api.forget(chat.bot.id, memory: memory.id)
                        memories?.removeAll { $0.id == memory.id }
                        problem = nil
                    } catch { problem = BotLibrary.message(error) }
                }
            }
            Button("キャンセル", role: .cancel) {}
        } message: { Text($0.text) }
    }

    private func load() async {
        revision += 1
        let mine = revision
        problem = nil
        do {
            let current = try await chat.api.memories(chat.bot.id)
            if mine == revision && !Task.isCancelled { memories = current }
        } catch {
            guard mine == revision && !Task.isCancelled else { return }
            if BotLibrary.accessLost(error) { memories = nil }
            problem = BotLibrary.message(error)
        }
    }
}

struct MobileBotConnections: View {
    let chat: BotChat
    let schedule: () -> Void
    @State private var rows: [BotConnection] = []
    @State private var problem: String?
    @State private var loading = true
    @State private var directory = false

    var body: some View {
        VStack(spacing: 0) {
            BotPageHeader(title: "外部接続", chat: chat)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if loading { ProgressView().frame(maxWidth: .infinity) }
                    if let problem {
                        ChatLoadFailure(title: "接続先を確認できません", detail: problem) { Task { await load() } }
                    }
                    section("使用中のサービス", active: true)
                    section("利用できるサービス", active: false)
                    if !loading && rows.isEmpty && problem == nil {
                        Text("登録された接続先はありません。").foregroundStyle(.secondary)
                    }
                    Text("このテナントの接続状況です。Bot が利用できる範囲は個別の許可に従います。Gmail の新着確認は「予定と自動実行」から設定できます。")
                        .font(.subheadline).foregroundStyle(.secondary).lineSpacing(6)
                    Button { directory = true } label: {
                        HomeRow(symbol: "square.grid.2x2", title: "接続の管理と Marketplace")
                    }.buttonStyle(.plain)
                }.homeColumn().padding(.vertical, 30)
            }.refreshable { await load() }
            HomeAction(title: "予定と自動実行を確認", symbol: "clock", color: HomeStyle.fill,
                       foreground: HomeStyle.ink, action: schedule)
                .homeColumn().padding(.vertical, 14)
        }
        .sheet(isPresented: $directory) { BotConnectionsView(api: chat.api) }
        .task { await load() }
    }

    @ViewBuilder private func section(_ title: String, active: Bool) -> some View {
        let services = rows.filter { $0.active == active }
        if !services.isEmpty {
            Text(title).font(.subheadline.bold()).padding(.top, active ? 0 : 24)
            ForEach(services) { service in
                Button {
                    if service.name.localizedCaseInsensitiveContains("gmail") { schedule() }
                    else { directory = true }
                } label: {
                    HStack(spacing: 16) {
                        let mail = service.name.localizedCaseInsensitiveContains("mail")
                        Image(systemName: mail ? "envelope" : service.name.contains("カレンダー") ? "calendar" : "link")
                            .font(.title3).foregroundStyle(mail ? .red : .blue)
                            .frame(width: 48, height: 48)
                            .background((mail ? Color.red : .blue).opacity(0.1), in: Circle())
                        VStack(alignment: .leading, spacing: 5) {
                            Text(service.name).font(.headline)
                            if !service.detail.isEmpty {
                                Text(service.detail).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                            }
                        }
                        Spacer(minLength: 0)
                        Text(service.state).font(.caption.weight(.medium))
                            .foregroundStyle(service.active ? Color.green : .secondary)
                    }
                    .multilineTextAlignment(.leading).padding(.vertical, 12).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Divider()
        }
    }

    private func load() async {
        guard !Task.isCancelled else { return }
        loading = true
        problem = nil
        defer { loading = false }
        do { rows = try await chat.api.connections(.integrations) }
        catch {
            rows = []
            problem = BotLibrary.message(error)
        }
    }
}
