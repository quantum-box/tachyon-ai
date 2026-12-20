import SwiftUI

/// No chat history or attachments are sent as part of a Mac request.
struct BotMacRequestsView: View {
    let library: BotLibrary
    let bot: BotInfo
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [BotMacTarget]?
    @State private var selection: String?
    @State private var input = BotMacBrief()
    @State private var confirmation: BotMacAction?
    @State private var error: String?
    @State private var feedback: String?
    @State private var serial = 0
    @State private var busy = false
    @State private var registering = false
    @State private var examining: BotMacTarget?

    private var target: BotMacTarget? { entries?.first { $0.id == selection } }
    private var confirming: Bool { confirmation != nil || examining != nil || registering }

    var body: some View {
        NavigationStack {
            Form {
                if let message = error ?? feedback {
                    Section {
                        Label(message, systemImage: "info.circle").foregroundStyle(.secondary)
                    }
                }
                if let confirmation, let target {
                    review(confirmation, target: target)
                } else if let entries {
                    destinations(entries)
                    if let target {
                        progress(target)
                        if !target.state.busy { editor(target) }
                    }
                    #if os(macOS) && SWIFT_PACKAGE
                    if let host = library.macHost {
                        Section {
                            Button { registering = true } label: {
                                Label("この Mac を登録", systemImage: "folder.badge.plus")
                            }.disabled(entries.count >= 8)
                        } footer: {
                            Text("このアプリの起動中に依頼を受け取ります。1 つの Bot に 8 か所まで登録できます。")
                        }
                        .sheet(isPresented: $registering) {
                            BotMacRegistrationView(host: host, bot: bot) { saved in
                                serial += 1
                                selection = saved.id
                                self.entries = entries + [saved]
                                feedback = nil
                            }
                        }
                    }
                    #endif
                } else if error == nil {
                    ProgressView("登録先を確認しています…")
                }
            }
            .formStyle(.grouped)
            .disabled(busy)
            .navigationTitle(confirmation == nil ? "Mac に実装を依頼" : "内容の確認")
            .toolbar {
                if confirmation == nil {
                    ToolbarItem(placement: .automatic) {
                        Button { Task { feedback = nil; await reload() } } label: {
                            Label("更新", systemImage: "arrow.clockwise")
                        }.disabled(busy)
                    }
                } else {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("戻る") { confirmation = nil }.disabled(busy)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }.disabled(busy)
                }
            }
        }
        #if os(macOS)
        .frame(width: 532, height: 610)
        #endif
        #if os(macOS) && SWIFT_PACKAGE
        .sheet(item: $examining) { selected in
            if let host = library.macHost, let draft = host.proposal(selected, bot: bot.id) {
                BotChangeReview(target: selected, proposal: draft, bot: bot, host: host) {
                    feedback = $0
                }
            } else {
                Text("依頼の状態が変わりました。").padding()
                Button("閉じる") { examining = nil }.padding()
            }
        }
        #endif
        .interactiveDismissDisabled(busy)
        .task(id: confirming) {
            guard !confirming else { return }
            while !Task.isCancelled {
                await reload()
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
    }

    private func destinations(_ items: [BotMacTarget]) -> some View {
        Section {
            if items.isEmpty {
                Label("まだ登録先がありません", systemImage: "laptopcomputer")
                Text("Mac の「Tachyon AI Bot」で同じ Bot を開き、「Mac に実装を依頼」から「この Mac を登録」を選びます。")
                Text("Mac に pi-rs と Ollama が必要です。登録したらこの画面を更新してください。")
                    .foregroundStyle(.secondary)
            } else {
                Picker("作業フォルダ", selection: $selection) {
                    Text("選択してください").tag(String?.none)
                    ForEach(items) { item in Text(item.label).tag(Optional(item.id)) }
                }
                #if os(macOS) && SWIFT_PACKAGE
                if let target, let path = library.macHost?.location(target.id, bot: bot.id) {
                    Text(path).font(.caption.monospaced()).textSelection(.enabled)
                }
                #endif
            }
        } header: { Text(bot.name) }
    }

    private func progress(_ target: BotMacTarget) -> some View {
        Section {
            Label(target.state.title, systemImage: target.state.busy ? "clock" : "laptopcomputer")
            if let file = target.fileName { Text(file).font(.callout.monospaced()) }
            if let text = target.instruction { Text(text).textSelection(.enabled) }
            if target.state == .queued {
                Text("登録した Mac の専用アプリを起動してください。24 時間以内に受け取らないと失効します。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            #if os(macOS) && SWIFT_PACKAGE
            if let host = library.macHost {
                if let issue = host.issues[target.id] {
                    Text(issue).font(.callout).foregroundStyle(.secondary)
                }
                if host.proposal(target, bot: bot.id) != nil {
                    Button("差分を確認…") { examining = target }
                        .buttonStyle(.borderedProminent)
                }
            }
            #endif
            if target.state.busy, target.state != .applying, let id = target.requestId {
                Button("依頼を取り消す…", role: .destructive) { confirmation = .cancel(target.id, id) }
            }
        } footer: {
            if let last = target.lastSeenAt { Text("Mac の最終接続　\(BotClock.display(last))") }
        }
    }

    @ViewBuilder private func editor(_ target: BotMacTarget) -> some View {
        Section {
            #if os(iOS)
            Text("ファイル名").font(.subheadline.weight(.medium))
            #endif
            TextField("ファイル名", text: $input.file, prompt: Text("src/hello.ts"))
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
            if !input.file.isEmpty && !BotMacBrief.validFile(input.file) {
                Text("フォルダ内のソースファイルを相対パスで指定してください。隠しファイルや上位フォルダは指定できません。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            #if os(iOS)
            Text("依頼内容").font(.subheadline.weight(.medium))
            #endif
            TextField("依頼内容", text: $input.instruction,
                      prompt: Text("名前を受け取って挨拶する関数を追加して"), axis: .vertical)
                .lineLimit(3...8)
            if input.text.utf8.count > 4096 {
                Text("依頼は 4,096 バイトまでです。").foregroundStyle(.secondary)
            } else if BotMacBrief.validFile(input.file), !input.text.isEmpty, !input.valid {
                Text("依頼文からタブや制御文字を取り除いてください。").foregroundStyle(.secondary)
            }
            Button("依頼内容を確認") { feedback = nil; confirmation = .submit(target, input) }
                .disabled(!input.valid)
        } header: {
            Text("作成・変更するファイル")
        } footer: {
            Text("親フォルダは先に作っておきます。対象は 12 KB 以内のテキスト 1 ファイルです。コードや秘密情報は入力しないでください。Mac で差分を確認してから反映します。")
        }
        Section {
            Button("登録を解除…", role: .destructive) { confirmation = .unregister(target.id) }
        }
    }

    private func review(_ action: BotMacAction, target: BotMacTarget) -> some View {
        Section {
            Text(target.label).font(.headline)
            switch action {
            case .submit(_, let brief):
                Text(brief.file).font(.callout.monospaced())
                Text(brief.text).textSelection(.enabled)
                Text("ファイル名と依頼文はサーバーを経由します。ソースと差分は登録した Mac の中だけで扱います。")
                    .foregroundStyle(.secondary)
                Button("この Mac に依頼する") { submit(action) }.buttonStyle(.borderedProminent)
            case .cancel:
                Text("「\(target.fileName ?? "")」への依頼を取り消します。作成中の案は反映できなくなります。")
                Button("依頼を取り消す", role: .destructive) { submit(action) }
            case .unregister:
                Text("このフォルダへの依頼を停止します。もう一度使うには Mac での再登録が必要です。")
                Button("登録を解除する", role: .destructive) { submit(action) }
            #if os(macOS) && SWIFT_PACKAGE
            case .register, .poll, .advance: EmptyView()
            #endif
            }
        } header: { Text(bot.name) }
    }

    private func reload() async {
        guard !busy, !confirming else { return }
        serial += 1
        let current = serial
        do {
            let list = try await library.api.macRequests(bot.id)
            guard serial == current, !confirming, !Task.isCancelled else { return }
            #if os(macOS) && SWIFT_PACKAGE
            try library.macHost?.reconcile(bot: bot.id, targets: list)
            #endif
            entries = list
            if selection == nil && list.count == 1 { selection = list.first?.id }
            if let selected = selection, !list.contains(where: { $0.id == selected }) {
                selection = nil
                input = BotMacBrief()
            }
            error = nil
        } catch {
            guard serial == current, !confirming, !Task.isCancelled else { return }
            entries = nil
            self.error = Self.message(error)
        }
    }

    private func submit(_ action: BotMacAction) {
        guard !busy else { return }
        busy = true
        serial += 1
        Task {
            defer { busy = false; confirmation = nil }
            do {
                let saved = try await library.api.manageMac(bot.id, action)
                input = BotMacBrief()
                if case .unregister(let id) = action {
                    selection = nil
                    entries?.removeAll { $0.id == id }
                    #if os(macOS) && SWIFT_PACKAGE
                    try library.macHost?.forget(id)
                    #endif
                } else if let saved, let i = entries?.firstIndex(where: { $0.id == saved.id }) {
                    entries?[i] = saved
                }
                feedback = nil
            } catch {
                entries = nil
                feedback = Self.message(error)
            }
        }
    }

    static func message(_ error: Error) -> String {
        if case TachyonAPI.APIError.http(let code, _, _) = error {
            switch code {
            case 400: return "ファイル名と依頼内容を確認してください。"
            case 404: return "この Bot では Mac への依頼を利用できません。"
            case 409: return "依頼か登録の状態が変わりました。更新して確認してください。"
            default: break
            }
        }
        #if os(macOS) && SWIFT_PACKAGE
        if let local = error as? BotWorkError { return local.localizedDescription }
        #endif
        return BotLibrary.message(error)
    }
}
