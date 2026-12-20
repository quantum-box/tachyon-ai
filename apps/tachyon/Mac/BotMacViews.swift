#if SWIFT_PACKAGE
import AppKit
import SwiftUI

struct BotMacRegistrationView: View {
    let host: BotMacHost
    let bot: BotInfo
    let onSaved: (BotMacTarget) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var folder: BotWorkFolder?
    @State private var name = ""
    @State private var error: String?
    @State private var saving = false

    private var label: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label("この Mac を登録", systemImage: "laptopcomputer").font(.title2.bold())
            Text("「\(bot.name)」で使うフォルダを 1 つ選びます。同じアカウントの iPhone や Web から依頼できます。")
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("作業フォルダ").font(.headline)
                        Spacer()
                        Button(folder == nil ? "フォルダを選択…" : "選び直す…", action: choose)
                    }
                    if let folder {
                        Text(verbatim: folder.path).font(.callout.monospaced())
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    Divider()
                    TextField("登録名", text: $name, prompt: Text("例　MacBook のデモ"))
                    Text("ほかの端末に表示する名前です。パスを含めずに 48 文字以内で指定してください。")
                        .font(.callout).foregroundStyle(.secondary)
                }.padding(8)
            }
            Text("このアプリの起動中に依頼が届くと、pi-rs が指定された 1 ファイルの変更案を作ります。反映にはこの Mac での確認が必要です。")
            Text("サーバーには登録名、相対ファイル名、依頼内容、処理状況が保存されます。フォルダの場所、元のコード、差分はこの Mac に残ります。")
                .font(.callout).foregroundStyle(.secondary)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("登録する", action: register)
                    .buttonStyle(.borderedProminent)
                    .disabled(folder == nil || !BotMacBrief.validLabel(label))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(22).frame(width: 480)
        .disabled(saving).interactiveDismissDisabled(saving)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.prompt = "選択"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            folder = try BotWorkFolder(url)
            name = BotMacBrief.validLabel(url.lastPathComponent) ? url.lastPathComponent : ""
            error = nil
        } catch {
            folder = nil
            name = ""
            self.error = BotMacRequestsView.message(error)
        }
    }

    private func register() {
        let selected = label
        guard let folder, BotMacBrief.validLabel(selected), !saving else { return }
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                let target = try await host.register(bot: bot.id, label: selected, folder: folder)
                onSaved(target)
                dismiss()
            } catch TachyonAPI.APIError.http(409, _, _) {
                error = "登録名が重複しているか、登録先が上限に達しました。一覧を確認してください。"
            } catch {
                self.error = BotMacRequestsView.message(error)
            }
        }
    }
}

/// Keep every line, including the final newline. Compare UTF-8 bytes since
/// different source spellings may compare equal under Unicode normalization.
struct BotLineDiff {
    struct Row {
        let old: Int?
        let new: Int?
        let text: String
    }
    let rows: [Row]
    let additions: Int
    let removals: Int

    init(before: String, after: String) {
        func lines(_ text: String) -> [String] {
            if text.isEmpty { return [] }
            let chunks = text.replacingOccurrences(of: "\r", with: "␍").components(separatedBy: "\n")
            return chunks.dropLast() + (chunks.last == "" ? [] : [(chunks.last ?? "") + " ⟨改行なし⟩"])
        }
        let old = lines(before)
        let new = lines(after)
        var removed = IndexSet()
        var added = IndexSet()
        // Bound the memory used by the shortest-edit calculation. For many
        // short lines, show the entire old file followed by the entire draft.
        if old.count + new.count > 2_000 {
            removed.insert(integersIn: old.indices)
            added.insert(integersIn: new.indices)
        } else {
            for edit in new.difference(from: old, by: { $0.utf8.elementsEqual($1.utf8) }) {
                switch edit {
                case .remove(let i, _, _): removed.insert(i)
                case .insert(let j, _, _): added.insert(j)
                }
            }
        }
        var result: [Row] = []
        var i = 0
        var j = 0
        while i < old.count || j < new.count {
            if removed.contains(i) {
                result.append(.init(old: i + 1, new: nil, text: old[i]))
                i += 1
            } else if added.contains(j) {
                result.append(.init(old: nil, new: j + 1, text: new[j]))
                j += 1
            } else {
                result.append(.init(old: i + 1, new: j + 1, text: new[j]))
                i += 1
                j += 1
            }
        }
        rows = result
        additions = added.count
        removals = removed.count
    }
}

struct BotChangeReview: View {
    let target: BotMacTarget
    let proposal: BotProposal
    let bot: BotInfo
    let host: BotMacHost
    let onFinish: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var applying: Bool?
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        let diff = BotLineDiff(before: proposal.before.source, after: proposal.after)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(proposal.before.existed ? "変更案" : "新規ファイル", systemImage: "doc.text")
                    .font(.title3.bold())
                Text(verbatim: proposal.before.file).font(.headline.monospaced()).textSelection(.enabled)
                Spacer()
                Text("+\(diff.additions)").foregroundStyle(.green)
                Text("−\(diff.removals)").foregroundStyle(.red)
            }
            Text(verbatim: host.location(target.id, bot: bot.id) ?? target.label)
                .font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            ScrollView {
                Text(verbatim: target.instruction ?? "").frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }.frame(maxHeight: 60)
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(diff.rows.indices, id: \.self) { index in
                        line(diff.rows[index])
                    }
                }.font(.body.monospaced()).textSelection(.enabled)
            }
            .defaultScrollAnchor(.topLeading, for: .alignment)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.background, in: .rect(cornerRadius: 8))
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            Text("pi-rs が作ったコードは実行していません。内容を確認してから反映してください。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("破棄…", role: .destructive) { applying = false }
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("あとで確認") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("反映…") { applying = true }.buttonStyle(.borderedProminent)
            }
        }
        .padding(20).frame(width: 790, height: 600)
        .disabled(saving).interactiveDismissDisabled(saving)
        .alert(applying == true ? "この Mac で反映しますか？" : "変更案を破棄しますか？",
               isPresented: Binding(get: { applying != nil }, set: { if !$0 { applying = nil } })) {
            if applying == true {
                Button("ファイルに反映") { decide(true) }
            } else {
                Button("変更案を破棄", role: .destructive) { decide(false) }
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("\(target.label) ／ \(proposal.before.file)")
        }
    }

    private func line(_ row: BotLineDiff.Row) -> some View {
        let color: Color = row.new == nil ? .red : (row.old == nil ? .green : .clear)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(row.old.map(String.init) ?? "").frame(width: 44, alignment: .trailing).foregroundStyle(.secondary)
            Text(row.new.map(String.init) ?? "").frame(width: 44, alignment: .trailing).foregroundStyle(.secondary)
            Text(row.new == nil ? "−" : (row.old == nil ? "+" : " "))
            Text(verbatim: row.text).fixedSize()
        }
        .padding(.vertical, 2).padding(.horizontal, 6)
        .frame(minWidth: 750, alignment: .leading)
        .background(color.opacity(0.13))
    }

    private func decide(_ apply: Bool) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await host.decide(bot: bot.id, target: target, apply: apply)
                onFinish(nil)
                dismiss()
            } catch {
                let text = BotMacRequestsView.message(error)
                if host.proposal(target, bot: bot.id) == nil {
                    onFinish(text)
                    dismiss()
                } else {
                    self.error = text
                }
            }
        }
    }
}
#endif
