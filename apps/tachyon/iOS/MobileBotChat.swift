import SwiftUI

struct MobileBotWelcome: View {
    let bot: BotInfo
    let created: Bool
    let choose: (String) -> Void
    @Environment(BotIcons.self) private var icons

    private var prompt: String {
        switch icons.value(bot) {
        case .note: "このメモから決定事項を抜き出して、担当者ごとに作業をまとめて。"
        case .calendar: "今日やることを一緒に整理して。"
        case .code: "このコードを確認して、改善点を教えて。"
        default: "どんなことを頼めるか教えて。"
        }
    }

    var body: some View {
        VStack(spacing: 26) {
            BotAvatar(icon: icons.value(bot), size: 80)
                .padding(.top, 82)
            Text(created ? "\(bot.name)を作成しました" : bot.name).font(.title2.bold())
            if !bot.description.isEmpty {
                Text(bot.description).font(.body).foregroundStyle(.secondary)
                    .lineSpacing(5).padding(.horizontal, 20)
            }
            Label(bot.visibility == "tenant" ? "テナントに共有" : "自分のみ",
                  systemImage: bot.visibility == "tenant" ? "person.2" : "lock")
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 16).padding(.vertical, 9)
                .background(HomeStyle.panel, in: Capsule())
            VStack(alignment: .leading, spacing: 14) {
                Text("こんなふうに頼めます").font(.footnote.bold()).foregroundStyle(.secondary)
                Button { choose(prompt) } label: {
                    HStack {
                        Text(prompt).font(.subheadline).multilineTextAlignment(.leading).lineSpacing(4)
                        Spacer()
                        Image(systemName: "arrow.up").foregroundStyle(.secondary)
                    }
                    .padding(16).frame(minHeight: 74)
                    .background(HomeStyle.fill, in: .rect(cornerRadius: 20))
                }.buttonStyle(.plain)
            }.padding(.top, 84)
        }
        .multilineTextAlignment(.center).frame(maxWidth: .infinity)
    }
}

struct MobileBotComposer: View {
    @Bindable var chat: BotChat
    let dictation: Dictation?
    var focused: FocusState<Bool>.Binding
    let schedule: () -> Void
    let memories: () -> Void
    let friends: () -> Void
    let mac: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            if let error = chat.error {
                HStack {
                    Text(error).font(.footnote).foregroundStyle(.red)
                    Spacer()
                    Button(chat.needsRefresh ? "読み直す" : "閉じる") {
                        if chat.needsRefresh { Task { await chat.refresh() } }
                        else { chat.error = nil }
                    }
                }
            }
            if chat.tooLong { Text("メッセージは64 KiB 以内にしてください。").foregroundStyle(.red) }
            if let dictation { HomeDictationStatus(dictation: dictation) }
            HStack(alignment: .bottom, spacing: 4) {
                Menu {
                    Button("予定と自動実行", systemImage: "clock", action: schedule)
                    Button("覚えていること", systemImage: "book", action: memories)
                    if chat.bot.canHaveFriends {
                        Button("Bot の友達", systemImage: chat.friends.waiting > 0 ? "person.2.badge.plus" : "person.2", action: friends)
                    }
                    if chat.bot.isPrivateOwner {
                        Button("Mac に実装を依頼", systemImage: "laptopcomputer", action: mac)
                    }
                    Menu("入力のヒント", systemImage: "lightbulb") {
                        ForEach(["今日やることを一緒に整理して", "返事は要点を3つまでにして。覚えておいて",
                                 "10分後に一度だけ、休憩しようと教えて"], id: \.self) { prompt in
                            Button(prompt) {
                                chat.draft += (chat.draft.isEmpty ? "" : "\n") + prompt
                                focused.wrappedValue = true
                            }
                        }
                    }
                } label: { HomeIcon(symbol: "plus", surrounded: false).foregroundStyle(HomeStyle.ink) }
                    .accessibilityLabel("Bot のメニュー")
                TextField("\(chat.bot.name)にメッセージ", text: $chat.draft, axis: .vertical)
                    .lineLimit(1...(focused.wrappedValue ? 7 : 1)).focused(focused)
                    .frame(minHeight: 44)
                    .onSubmit { if chat.canSend && (dictation?.phase ?? .idle) == .idle { chat.send() } }
                if !chat.draft.isEmpty && (dictation?.phase ?? .idle) == .idle {
                    PiRemoteRoundButton(symbol: "arrow.up", title: "送信", color: HomeStyle.ink, enabled: chat.canSend) {
                        chat.send()
                    }.keyboardShortcut(.return, modifiers: .command)
                } else if let dictation {
                    HomeMicrophone(dictation: dictation, text: $chat.draft) { focused.wrappedValue = false }
                }
            }
            .padding(8).homeSurface(30)
        }
        .homeColumn(inset: 20).padding(.vertical, 10)
    }
}
