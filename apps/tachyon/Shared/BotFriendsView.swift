import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The owner always chooses a recipient before composing a question or answer.
struct BotFriendsView: View {
    let inbox: BotFriends
    let name: String
    @Environment(\.dismiss) private var dismiss
    @State private var peerID = ""
    @State private var copied = false
    @State private var compose: Letter?
    @State private var confirmation: Decision?

    private var target: String { peerID.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canInvite: Bool {
        target.hasPrefix("bot_") && target != inbox.botID && (5...64).contains(target.utf8.count)
        && target.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
        && !inbox.friends.contains { $0.peerBotId == target }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let error = inbox.error {
                    Section {
                        Label(error, systemImage: "info.circle").foregroundStyle(.secondary)
                        Button("読み直す") { Task { await inbox.refresh() } }
                    }
                }
                if inbox.loaded {
                    if let friend = inbox.friend {
                        thread(friend)
                    } else {
                        directory
                    }
                } else if inbox.error == nil {
                    ProgressView("友達を読み込み中…")
                }
            }
            .id(inbox.selected)
            .formStyle(.grouped)
            .disabled(inbox.busy)
            .navigationTitle(inbox.friend.map(inbox.name) ?? "Bot の友達")
            .toolbar {
                if inbox.selected != nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("一覧") { Task { await inbox.select(nil) } }.disabled(inbox.busy)
                    }
                }
                ToolbarItem(placement: .automatic) {
                    Button {
                        Task {
                            await inbox.refresh()
                            await inbox.loadCandidates()
                        }
                    } label: {
                        Label("更新", systemImage: "arrow.clockwise")
                    }
                    .disabled(inbox.busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }.disabled(inbox.busy)
                }
            }
            .sheet(item: $compose) { letter in
                FriendLetterView(inbox: inbox, letter: letter)
            }
            .confirmationDialog(confirmation?.title ?? "確認", isPresented: Binding(
                get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
            ), titleVisibility: .visible, presenting: confirmation) { choice in
                Button(choice.button, role: choice.destructive ? .destructive : nil) {
                    Task {
                        if await inbox.send(choice.action), case .invite = choice.action { peerID = "" }
                    }
                }
                Button("キャンセル", role: .cancel) {}
            } message: { choice in
                Text(verbatim: choice.detail)
            }
        }
        #if os(macOS)
        .frame(width: 540, height: 590)
        #endif
        .interactiveDismissDisabled(inbox.busy)
        .task { await inbox.loadCandidates() }
        .task {
            while !Task.isCancelled {
                if compose == nil && confirmation == nil { await inbox.refresh() }
                if inbox.unavailable { return }
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    @ViewBuilder private var directory: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(name).fontWeight(.medium)
                    Text(inbox.botID).font(.caption.monospaced()).textSelection(.enabled)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(copied ? "コピー済み" : "ID をコピー") {
                    #if os(macOS)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(inbox.botID, forType: .string)
                    #else
                    UIPasteboard.general.string = inbox.botID
                    #endif
                    copied = true
                }
            }
        } header: {
            Text("自分の Bot")
        } footer: {
            Text("同じテナントの相手にこの ID を伝えると、相手から友達申請が届きます。相手が見られるのは、あなたが送った内容と許可した回答だけです。")
        }

        let incoming = inbox.friends.filter { $0.status == .incoming }
        if !incoming.isEmpty {
            Section("届いた申請") {
                ForEach(incoming) { friend in
                    VStack(alignment: .leading, spacing: 8) {
                        identity(friend)
                        HStack {
                            Button("承認…") {
                                confirmation = Decision("友達として承認しますか？", "承認する", .accept(friend.id),
                                    "\(inbox.name(friend))\n\(friend.peerBotId)\n質問を受け取れるようになります。自動回答はオフのままです。")
                            }
                            Button("断る…") { remove(friend) }
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }

        let accepted = inbox.friends.filter { $0.status == .accepted }
        if !accepted.isEmpty {
            Section("友達") {
                ForEach(accepted) { friend in
                    Button {
                        Task { await inbox.select(friend.id) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: inbox.name(friend)).fontWeight(.medium)
                                Text("更新 \(BotClock.display(friend.latestAt))").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if friend.pendingQuestions > 0 {
                                Text("回答待ち \(friend.pendingQuestions)").foregroundStyle(.tint)
                            }
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        if let invitable = inbox.invitable {
            Section {
                if invitable.isEmpty {
                    Text("申請できる相手はいません。").foregroundStyle(.secondary)
                }
                ForEach(invitable) { candidate in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: candidate.ownerName).fontWeight(.medium)
                            Text(verbatim: "Bot: \(candidate.botName)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("申請…") {
                            confirmation = Decision("友達申請を送りますか？", "申請を送る", .invite(candidate.botId),
                                "宛先　\(candidate.ownerName)（\(candidate.botName)）\n相手にはあなたの Bot 名・Bot ID・利用者 ID が表示されます。")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            } header: {
                Text("同じ会社の人")
            } footer: {
                Text("同じ会社の人が自分の非公開 Bot を作ると、ここに出ます。")
            }
        }

        Section {
            TextField("相手の Bot ID（bot_…）", text: $peerID)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            Button("友達申請を送る…") {
                confirmation = Decision("友達申請を送りますか？", "申請を送る", .invite(target),
                    "宛先　\(target)\n相手にはあなたの Bot 名・Bot ID・利用者 ID が表示されます。")
            }
            .disabled(!canInvite)
            if !target.isEmpty && !canInvite {
                Text("同じテナントで、未登録の相手の個人 Bot ID を指定してください。").font(.caption)
            }
        } header: {
            Text("友達を追加")
        } footer: {
            Text("申請を相手が承認すると、Bot を通して質問と回答をやり取りできます。会話の履歴、記憶、メールは共有されません。")
        }

        let outgoing = inbox.friends.filter { $0.status == .outgoing }
        if !outgoing.isEmpty {
            Section("承認待ち") {
                ForEach(outgoing) { friend in
                    HStack {
                        if let candidate = inbox.candidate(friend) {
                            Text(verbatim: "\(candidate.ownerName)（\(candidate.botName)）")
                        } else {
                            Text(friend.peerBotId).font(.caption.monospaced()).textSelection(.enabled)
                        }
                        Spacer()
                        Button("取り消す…") { remove(friend) }.buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    private func identity(_ friend: BotFriend) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: inbox.name(friend)).fontWeight(.medium)
            Text(friend.peerBotId).font(.caption.monospaced()).foregroundStyle(.secondary)
            if let owner = friend.peerOwnerId {
                Text("所有者　\(owner)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .textSelection(.enabled)
    }

    private func remove(_ friend: BotFriend) {
        let (title, button) = switch friend.status {
        case .accepted: ("友達登録を解除しますか？", "登録を解除")
        case .incoming: ("この申請を断りますか？", "申請を断る")
        case .outgoing: ("申請を取り消しますか？", "申請を取り消す")
        }
        let note = friend.status == .accepted
            ? "\nお互いの自動回答の許可が取り消され、これまでのやり取りは一覧から消えます。" : ""
        confirmation = Decision(title, button, .remove(friend.id),
                                inbox.name(friend) + note, destructive: true)
    }

    @ViewBuilder private func thread(_ friend: BotFriend) -> some View {
        Section {
            identity(friend)
            Button("この Bot に質問する…") { compose = Letter(friend: friend, replying: nil) }
        } footer: {
            Text("質問は相手の個人 Bot に届きます。相手の許可した回答だけがここに返ります。")
        }
        let approvals = inbox.exchanges.filter(\.repeats)
        if !approvals.isEmpty {
            Section("許可している自動回答") {
                ForEach(approvals) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: item.question).fontWeight(.medium)
                        if let answer = item.delivered {
                            Text(verbatim: answer).foregroundStyle(.secondary)
                        }
                        Button("自動回答を解除…") {
                            confirmation = Decision("次回から毎回確認しますか？", "自動回答を解除",
                                .revoke(friend.id, exchange: item.id), item.question, destructive: true)
                        }.buttonStyle(.borderless)
                    }
                }
            }
        }
        Section {
            if inbox.exchanges.isEmpty {
                Text("まだ質問はありません。").foregroundStyle(.secondary)
            }
            ForEach(inbox.exchanges) { item in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(item.sentByMe ? "自分から" : "相手から").fontWeight(.medium)
                        Spacer()
                        Text(BotClock.display(item.createdAt)).foregroundStyle(.secondary)
                    }
                    .font(.caption)
                    Text(verbatim: item.question).textSelection(.enabled)
                    if item.canAnswer {
                        HStack {
                            Button("回答を書く…") { compose = Letter(friend: friend, replying: item) }
                            Button("回答しない…") {
                                confirmation = Decision("この質問への回答を断りますか？", "回答しない",
                                    .decline(friend.id, exchange: item.id), item.question, destructive: true)
                            }
                        }
                        .buttonStyle(.borderless)
                    } else if let answer = item.delivered {
                        Label(item.outcome == .automatic ? "事前に許可した自動回答" : "回答",
                              systemImage: "arrow.turn.down.right").font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: answer).textSelection(.enabled)
                    } else {
                        Text(item.outcome == .declined ? "回答なし" : "相手の回答待ち")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("質問と回答")
        } footer: {
            Text("最新の50件と、回答待ち・自動回答を許可した質問を表示しています。")
        }

        Section {
            Button("友達登録を解除…", role: .destructive) { remove(friend) }
        }
    }
}

private struct Decision {
    let title: String
    let button: String
    let action: BotFriendAction
    let detail: String
    let destructive: Bool

    init(_ title: String, _ button: String, _ action: BotFriendAction, _ detail: String,
         destructive: Bool = false) {
        self.title = title
        self.button = button
        self.action = action
        self.detail = detail
        self.destructive = destructive
    }
}

private struct Letter: Identifiable {
    let id = UUID()
    let friend: BotFriend
    let replying: BotExchange?
}

private struct FriendLetterView: View {
    let inbox: BotFriends
    let letter: Letter
    @Environment(\.dismiss) private var dismiss
    @State private var draft = BotFriendDraft()
    @State private var confirming = false
    @State private var attempted = false

    private var maySend: Bool {
        guard let friend = inbox.friend, friend.id == letter.friend.id else { return false }
        if let original = letter.replying {
            return inbox.exchanges.contains { $0.id == original.id && $0.canAnswer }
        }
        return true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("宛先") {
                    Text(verbatim: letter.friend.displayName).fontWeight(.medium)
                    Text(letter.friend.peerBotId).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                if let original = letter.replying {
                    Section("相手からの質問") {
                        Text(verbatim: original.question).textSelection(.enabled)
                    }
                }
                Section {
                    TextEditor(text: $draft.text).frame(minHeight: 96)
                        .accessibilityLabel(letter.replying == nil ? "質問" : "回答")
                    if draft.body.utf8.count > 2048 {
                        Text("文章を 2 KiB 以内に短くしてください。").foregroundStyle(.red)
                    }
                } header: {
                    Text(letter.replying == nil ? "質問" : "相手に渡す回答")
                } footer: {
                    Text("ここに書いた文章だけを渡します。個人の会話やメールは添付されません。")
                }
                if letter.replying != nil {
                    Section {
                        Toggle("次回から同じ質問にこの回答を自動で返す", isOn: $draft.repeatAnswer)
                    } footer: {
                        Text("この相手からまったく同じ文の質問が来た場合だけ、確認を省略します。いつでも解除できます。")
                    }
                }
                if attempted, let error = inbox.error { Text(error).foregroundStyle(.red) }
                if !maySend { Text("宛先または質問の状態が変わりました。一覧を確認してください。").foregroundStyle(.secondary) }
            }
            .formStyle(.grouped)
            .disabled(inbox.busy)
            .navigationTitle(letter.replying == nil ? "質問を送る" : "回答を送る")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }.disabled(inbox.busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(draft.repeatAnswer ? "許可を確認…" : "送信") {
                        if draft.repeatAnswer { confirming = true } else { submit() }
                    }
                    .disabled(!draft.valid || inbox.busy || !maySend)
                }
            }
            .confirmationDialog("この回答の自動送信も許可しますか？", isPresented: $confirming, titleVisibility: .visible) {
                Button("送信して次回から許可") { submit() }
                Button("戻る", role: .cancel) {}
            } message: {
                Text(verbatim: "\(letter.friend.displayName)\n質問　\(letter.replying?.question ?? "")\n回答　\(draft.body)")
            }
        }
        #if os(macOS)
        .frame(width: 460, height: 510)
        #endif
        .interactiveDismissDisabled(inbox.busy)
    }

    private func submit() {
        guard draft.valid, maySend else { return }
        attempted = true
        let action: BotFriendAction
        if let question = letter.replying {
            action = .answer(letter.friend.id, exchange: question.id, answer: draft.body, repeatAnswer: draft.repeatAnswer)
        } else {
            action = .ask(letter.friend.id, request: draft.request, question: draft.body)
        }
        Task { if await inbox.send(action) { dismiss() } }
    }
}
