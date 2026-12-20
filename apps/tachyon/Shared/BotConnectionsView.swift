import SwiftUI

struct BotConnectionsView: View {
    let api: BotAPI
    @Environment(\.dismiss) private var dismiss
    @State private var directory = BotDirectory.integrations
    @State private var keyword = ""
    @State private var rows: [BotConnection]?
    @State private var error: String?
    @State private var revision = 0

    private var filtered: [BotConnection] {
        let needle = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return rows ?? [] }
        return (rows ?? []).filter { row in
            [row.name, row.detail, row.id].contains { $0.localizedCaseInsensitiveContains(needle) }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker("接続先の種類", selection: $directory) {
                    ForEach(BotDirectory.allCases) { group in
                        Text(group.rawValue).tag(group)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text(directory == .marketplace
                     ? "テナントの Agent 向けの機能です。導入しても、この Bot にツールの利用権限は付きません。"
                     : "このテナントの接続状況です。Bot が Gmail を確認する範囲は「予定と自動実行」で設定します。")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                TextField("名前や説明で検索", text: $keyword).textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                contents.frame(maxWidth: .infinity, maxHeight: .infinity)
                if let console = api.console {
                    Link(destination: console.url(for: directory)) {
                        Label(directory.rawValue + "の管理画面を開く", systemImage: "arrow.up.right.square")
                    }
                }
            }
            .padding()
            .navigationTitle("外部接続と Marketplace")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    Button { revision += 1 } label: { Label("更新", systemImage: "arrow.clockwise") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }
                }
            }
            .onChange(of: directory) {
                keyword = ""
                rows = nil
                error = nil
            }
            .task(id: "\(directory.id)/\(revision)") {
                let selected = directory
                let current = revision
                rows = nil
                error = nil
                do {
                    let found = try await api.connections(selected)
                    guard !Task.isCancelled, selected == directory, revision == current else { return }
                    rows = found
                } catch {
                    guard !Task.isCancelled, selected == directory, revision == current else { return }
                    if case TachyonAPI.APIError.http(404, _, _) = error {
                        self.error = "この環境ではこの一覧を利用できません。"
                    } else {
                        self.error = BotLibrary.message(error)
                    }
                }
            }
        }
        #if os(macOS)
        .frame(width: 490, height: 550)
        #endif
    }

    @ViewBuilder private var contents: some View {
        if let error {
            VStack(spacing: 12) {
                Text(error).foregroundStyle(.secondary)
                Button("読み直す") { revision += 1 }
            }
        } else if rows == nil {
            ProgressView("一覧を確認中…")
        } else if filtered.isEmpty {
            Text(keyword.isEmpty ? "表示できる項目がありません。" : "一致する項目がありません。")
                .foregroundStyle(.secondary)
        } else {
            List(filtered) { item in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: item.name).fontWeight(.medium)
                        Spacer()
                        Text(item.state).font(.caption)
                            .foregroundStyle(item.active ? Color.accentColor : .secondary)
                            .layoutPriority(1)
                    }
                    if !item.detail.isEmpty {
                        Text(verbatim: item.detail).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            }
            .listStyle(.plain)
        }
    }
}
