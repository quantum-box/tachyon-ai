import SwiftUI

/// All of these settings belong to this person, also for a shared Bot.
struct BotActivityView: View {
    let chat: BotChat
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var showingConnections = false
    @State private var checkingGmail = false
    @State private var gmailStatus: BotGmailConnection?
    @State private var gmailStatusError: String?
    @State private var confirm: BotChange?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if let triggers = chat.triggers { settings(triggers) }
                if let problem = error ?? chat.triggerError {
                    Text(problem).foregroundStyle(.red)
                    Button("読み直す") {
                        error = nil
                        Task { await chat.readTriggers() }
                    }
                } else if chat.triggers == nil || chat.changing {
                    ProgressView()
                }
            }
            .formStyle(.grouped)
            .disabled(chat.changing)
            .navigationTitle("予定と自動実行")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }.disabled(chat.changing)
                }
            }
            .sheet(isPresented: $editing) {
                if let triggers = chat.triggers {
                    BotScheduleEditor(chat: chat, triggers: triggers)
                }
            }
            .sheet(isPresented: $showingConnections) {
                BotConnectionsView(api: chat.api)
            }
            .confirmationDialog(
                confirmationTitle, isPresented: Binding(
                    get: { confirm != nil }, set: { if !$0 { confirm = nil } }
                ), titleVisibility: .visible, presenting: confirm
            ) { change in
                switch change {
                case .mailAccess(true): Button("この Bot に許可") { apply(change) }
                case .mailAccess(false): Button("確認を止める", role: .destructive) { apply(change) }
                case .mail: Button("有効にする") { apply(change) }
                case .pause: Button("一時停止") { apply(change) }
                default: Button("取り消す", role: .destructive) { apply(change) }
                }
                Button("戻る", role: .cancel) {}
            } message: { change in
                switch change {
                case .mailAccess(true):
                    Text("受信連携で許可したあなたの Gmail を、この Bot が依頼に応じて読みます。会話から新着確認をオンにできるようになります。")
                case .mailAccess(false):
                    Text("次回からチャット、定期予定、再確認でメールを読みません。新着の自動確認と定期予定のメール確認もオフになります。予定そのものと過去の回答は残ります。")
                case .mail:
                    Text("受信連携で許可したメールを Bot が読み、必要なときにこの会話で知らせます。モデルの利用料がかかります。")
                case .pause:
                    Text("保留中のお知らせと停止中の予定は、再開しても届きません。")
                default:
                    Text("この会話の予定から削除されます。")
                }
            }
        }
        #if os(macOS)
        .frame(width: 490, height: 590)
        #endif
        .interactiveDismissDisabled(chat.changing)
        .task { await chat.readTriggers() }
    }

    private var confirmationTitle: String {
        switch confirm {
        case .mailAccess(true): return "この Bot に Gmail の確認を許可しますか？"
        case .mailAccess(false): return "この Bot の Gmail 確認を止めますか？"
        case .pause: return "自動実行を一時停止しますか？"
        case .mail: return "Gmail の新着で Bot を起動しますか？"
        case .cancelFollowUp: return "この連絡を取り消しますか？"
        default: return "定期予定を取り消しますか？"
        }
    }

    @ViewBuilder
    private func settings(_ triggers: BotTriggers) -> some View {
        Section {
            LabeledContent("自動実行", value: triggers.paused ? "一時停止中" : (triggers.hasActivity ? "設定済み" : "未設定"))
            if let pausedUntil = triggers.pausedUntil {
                LabeledContent("再開予定", value: BotClock.display(pausedUntil))
            }
            LabeledContent("最後に確認", value: triggers.lastCheckedAt.map(BotClock.display) ?? "まだありません")
            LabeledContent("最後のお知らせ", value: triggers.lastNotifiedAt.map(BotClock.display) ?? "まだありません")
            if triggers.paused {
                Button("再開") { apply(.pause(false)) }
            } else if triggers.hasActivity {
                Button("一時停止…") { confirm = .pause(true) }
            }
        } footer: {
            Text("アプリを閉じてもサーバーで動きます。お知らせはこの会話に届きます。自動実行にもモデルの利用料がかかります。")
        }

        mailSettings(triggers)

        Section {
            Button { showingConnections = true } label: {
                Label("外部接続と Marketplace", systemImage: "cable.connector")
            }
        }

        Section("定期予定") {
            if let schedule = triggers.schedule {
                Text(BotScheduleDraft(schedule: schedule).label + "（\(schedule.timezone)）")
                Text(schedule.task).foregroundStyle(.secondary)
                if schedule.readsMail { Label("メールも確認", systemImage: "envelope") }
                if let next = schedule.nextAt {
                    LabeledContent("次回（端末の時刻）", value: BotClock.display(next))
                }
            }
            if triggers.scheduleAvailable {
                Button(triggers.schedule == nil ? "予定を追加" : "予定を変更") { editing = true }
            } else {
                Text("この環境では時刻による自動実行は停止中です。").foregroundStyle(.secondary)
            }
            if triggers.schedule != nil {
                Button("予定を取り消す…", role: .destructive) { confirm = .clearSchedule }
            }
        }

        Section("一度だけの連絡") {
            if triggers.followUps.isEmpty {
                Text("「10分後に休憩を知らせて」のように会話で頼めます。").foregroundStyle(.secondary)
            }
            ForEach(triggers.followUps) { followUp in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(BotClock.display(followUp.dueAt)).fontWeight(.medium)
                        Text(followUp.reason).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("取り消す…") { confirm = .cancelFollowUp(followUp.id) }
                        .buttonStyle(.borderless)
                }
            }
        }

    }

    private func mailSettings(_ triggers: BotTriggers) -> some View {
        Section {
            switch triggers.mailAllowed {
            case .unsupported:
                Text("新着での起動と定期予定での確認は個別に設定できます。両方オフでも会話で依頼すれば、受信連携で許可されたメールを読めます。")
                    .foregroundStyle(.secondary)
            case .inherited:
                Text("現在は受信連携の許可と、会話での依頼や予定に従って確認します。")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("この Bot に許可…") { confirm = .mailAccess(true) }
                        .disabled(!triggers.mailAvailable)
                    Spacer()
                    Button("確認を止める…") { confirm = .mailAccess(false) }
                }
                .buttonStyle(.borderless)
            case .allowed, .blocked:
                Toggle("この Bot に Gmail の確認を許可", isOn: Binding(
                    get: { triggers.mailAllowed == .allowed },
                    set: { confirm = .mailAccess($0) }))
                    .disabled(!triggers.mailAvailable && triggers.mailAllowed != .allowed)
            }
            Toggle("Gmail の新着で起動", isOn: Binding(
                get: { triggers.mailEnabled },
                set: { if $0 { confirm = .mail(true) } else { apply(.mail(false)) } }))
            .disabled(!triggers.canCheckMail && !triggers.mailEnabled)
            Button {
                checkingGmail = true
            } label: {
                Label("受信連携の状態を確認", systemImage: "checkmark.circle")
            }
            .disabled(checkingGmail)
            .task(id: checkingGmail) {
                guard checkingGmail else { return }
                defer { checkingGmail = false }
                gmailStatus = nil
                gmailStatusError = nil
                do {
                    gmailStatus = try await chat.api.gmailConnection()
                } catch {
                    guard !Task.isCancelled else { return }
                    gmailStatusError = BotLibrary.message(error)
                }
            }
            if checkingGmail {
                ProgressView("受信連携を確認中…")
            } else if let gmailStatus {
                Text(gmailStatus.label).foregroundStyle(.secondary)
            } else if let gmailStatusError {
                Text(gmailStatusError).foregroundStyle(.red)
            }
        } header: {
            Label("Gmail（受信）", systemImage: "envelope")
        } footer: {
            if triggers.mailAllowed == .blocked {
                Text("この Bot は会話からの依頼でも、自動実行でもメールを読みません。")
            } else if triggers.mailAvailable {
                Text(gmailStatus == nil
                     ? "あなたの Gmail の受信連携が必要です。新着で起動すると、必要なときだけこの会話で知らせます。"
                     : "新着で起動すると、必要なときだけこの会話で知らせます。送信の権限は使いません。")
            } else {
                Text("この環境では Gmail の自動確認を利用できません。")
            }
        }
    }

    private func apply(_ change: BotChange) {
        error = nil
        Task {
            do { try await chat.change(change) }
            catch { self.error = BotLibrary.message(error) }
        }
    }
}

private struct BotScheduleEditor: View {
    let chat: BotChat
    let triggers: BotTriggers
    @State private var draft: BotScheduleDraft
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(chat: BotChat, triggers: BotTriggers) {
        self.chat = chat
        self.triggers = triggers
        _draft = State(initialValue: BotScheduleDraft(schedule: triggers.schedule))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let custom = draft.customCron {
                        LabeledContent("会話で決めた予定", value: custom)
                        Button("曜日・時刻を指定し直す") { draft.customCron = nil }
                    } else {
                        Picker("繰り返し", selection: $draft.day) {
                            ForEach(BotScheduleDraft.days, id: \.0) { entry in Text(entry.1).tag(entry.0) }
                        }
                        DatePicker("時刻", selection: $draft.time, displayedComponents: .hourAndMinute)
                            .environment(\.timeZone, BotScheduleDraft.clock)
                            .accessibilityValue(draft.label)
                    }
                    LabeledContent("タイムゾーン", value: draft.timezone)
                } footer: {
                    Text("定期予定はこの会話に1件です。保存すると現在の予定が置き換わります。")
                }
                Section {
                    TextField("例　今日の優先事項を3つ聞いて", text: $draft.task, axis: .vertical)
                        .lineLimit(3...6)
                    Toggle("Gmail も確認する", isOn: $draft.readsMail)
                        .disabled(!triggers.canCheckMail && !draft.readsMail)
                } header: {
                    Text("毎回してほしいこと")
                } footer: {
                    if triggers.mailAllowed == .blocked {
                        Text("この Bot の Gmail 確認はオフです。変更するには「予定と自動実行」で許可してください。")
                    } else {
                        Text("メールの確認を選ぶと、新着での起動がオフでも前回以降のメールを読みます。受信連携が必要です。")
                    }
                }
                if draft.task.utf8.count > 2048 {
                    Text("依頼の文を2 KiB 以内に短くしてください。").foregroundStyle(.red)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            .disabled(chat.changing)
            .navigationTitle("定期予定")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }.disabled(chat.changing)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task {
                            do {
                                try await chat.change(.schedule(draft.value))
                                dismiss()
                            } catch { self.error = BotLibrary.message(error) }
                        }
                    }
                    .disabled(chat.changing || !draft.isValid)
                }
            }
        }
        #if os(macOS)
        .frame(width: 440, height: 435)
        #endif
        .interactiveDismissDisabled(chat.changing)
    }
}

struct BotMemoriesView: View {
    let chat: BotChat
    @Environment(\.dismiss) private var dismiss
    @State private var items: [BotMemory]?
    @State private var deleting: BotMemory?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let problem = error {
                    Text(problem).foregroundStyle(.red)
                    Button("読み直す") { Task { await load() } }
                }
                if let items {
                    Section {
                        if items.isEmpty {
                            Text("「覚えておいて」と頼むと、ここに表示されます。").foregroundStyle(.secondary)
                        }
                        ForEach(items) { memory in
                            HStack {
                                Text(memory.text).textSelection(.enabled)
                                Spacer()
                                Button { deleting = memory } label: {
                                    Label("忘れる", systemImage: "trash").labelStyle(.iconOnly)
                                }
                                .buttonStyle(.borderless)
                                .help("忘れる")
                            }
                        }
                    } footer: {
                        Text("この Bot とあなたの会話だけで使います。忘れさせても、元の発言は履歴に残ります。")
                    }
                } else if error == nil { ProgressView() }
            }
            .navigationTitle("覚えていること")
            .disabled(busy)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }.disabled(busy)
                }
            }
            .confirmationDialog("この記憶を忘れさせますか？", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }
            ), titleVisibility: .visible, presenting: deleting) { memory in
                Button("忘れる", role: .destructive) {
                    Task {
                        busy = true
                        defer { busy = false }
                        do {
                            try await chat.api.forget(chat.bot.id, memory: memory.id)
                            items?.removeAll { $0.id == memory.id }
                            error = nil
                        } catch { self.error = BotLibrary.message(error) }
                    }
                }
                Button("キャンセル", role: .cancel) {}
            } message: { memory in Text(memory.text) }
        }
        #if os(macOS)
        .frame(width: 460, height: 420)
        #endif
        .task { await load() }
    }

    private func load() async {
        error = nil
        do { items = try await chat.api.memories(chat.bot.id) }
        catch { self.error = BotLibrary.message(error) }
    }
}
