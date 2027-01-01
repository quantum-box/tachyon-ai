import SwiftUI

struct DiffTotals: View {
    let added: Int
    let removed: Int
    var body: some View {
        HStack(spacing: 9) {
            Text("+\(added)").foregroundStyle(.green).accessibilityLabel("\(added) 行追加")
            Text("−\(removed)").foregroundStyle(.red).accessibilityLabel("\(removed) 行削除")
        }
        .fontWeight(.semibold).monospacedDigit().fixedSize()
    }
}

/// Keep the counts within reach without inserting a full-width card into the transcript.
struct DiffSummaryButton: View {
    let changes: WorkspaceDiff
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                if changes.truncated { Image(systemName: "scissors") }
                ViewThatFits(in: .horizontal) {
                    Text("\(changes.files.count)件のファイル").fixedSize()
                    Label("\(changes.files.count)", systemImage: "doc.on.doc").fixedSize()
                    Image(systemName: "plus.forwardslash.minus")
                }
                HStack(spacing: 6) {
                    Text("+" + WorkspaceDiff.compactCount(changes.additions))
                        .foregroundStyle(Color(uiColor: .systemGreen))
                    Text("−" + WorkspaceDiff.compactCount(changes.deletions))
                        .foregroundStyle(Color(uiColor: .systemRed))
                }.monospacedDigit().fontWeight(.medium).layoutPriority(1)
            }
            .font(.caption).foregroundStyle(HomeStyle.muted).lineLimit(1)
            .padding(.horizontal, 14).frame(minHeight: 30)
            .padding(.vertical, 1)
            .glassEffect(.regular.interactive(), in: .capsule)
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("変更を確認")
        .accessibilityValue((changes.truncated ? "一部の差分、" : "") +
            "\(changes.files.count)件のファイル、\(changes.additions)行追加、\(changes.deletions)行削除")
        .padding(.horizontal, 20)
    }
}

struct DiffFileCard: View {
    let file: WorkspaceDiff.File

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(file.path.isEmpty ? "変更内容" : file.path)
                    .font(.subheadline.monospaced()).textSelection(.enabled)
                Spacer()
                DiffTotals(added: file.additions, removed: file.deletions).font(.footnote)
            }
            .padding(16)
            Divider()
            ForEach(file.lines) { line in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if let number = file.numbers[line.id] {
                        Text(String(number)).foregroundStyle(.secondary).frame(minWidth: 18, alignment: .trailing)
                    }
                    // Wrap the complete line, including headers and +/- signs.
                    Text(line.text.isEmpty ? " " : line.text)
                        .foregroundStyle(ink(line.kind))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.caption.monospaced())
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background { Rectangle().fill(tint(line.kind)) }
            }
        }
        .padding(.bottom, 10)
        .background(HomeStyle.panel, in: .rect(cornerRadius: 18))
    }

    private func tint(_ kind: PiRemoteLine.Kind) -> Color {
        switch kind {
        case .added: .green.opacity(0.13)
        case .removed: .red.opacity(0.12)
        default: .clear
        }
    }

    private func ink(_ kind: PiRemoteLine.Kind) -> Color {
        switch kind {
        case .added: Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .systemGreen :
            UIColor(red: 0, green: 0.39, blue: 0.20, alpha: 1) })
        case .removed: Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .systemRed :
            UIColor(red: 0.72, green: 0.10, blue: 0.13, alpha: 1) })
        case .header, .hunk: .secondary
        default: .primary
        }
    }
}

struct PiRemoteDiffScreen: View {
    let connection: PiRemoteConnection
    @Binding var changes: WorkspaceDiff?
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HomeHeader(title: "変更", subtitle: connection.transcript.map { PiRemoteText.line($0.session.title) }) {
                HomeButton(title: "閉じる", symbol: "xmark") { dismiss() }
            } trailing: { EmptyView() }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if let session = connection.transcript?.session {
                        Label(PiRemoteText.visible(session.folder), systemImage: "folder")
                            .font(.footnote.monospaced()).textSelection(.enabled)
                    }
                    if let error {
                        ChatLoadFailure(title: "変更を読み込めませんでした", detail: error) { Task { await load() } }
                    } else if let changes {
                        if changes.truncated {
                            Label("差分の一部を表示しています。件数は表示範囲の集計です。", systemImage: "scissors")
                                .font(.footnote)
                        }
                        if changes.files.isEmpty {
                            PiRemoteEmpty(symbol: "checkmark.circle", title: "変更はありません",
                                          text: "このフォルダに、まだ確定していない変更はありません。")
                        } else {
                            HStack {
                                Text("\(changes.files.count)ファイルの変更").font(.title2.bold())
                                Spacer()
                                DiffTotals(added: changes.additions, removed: changes.deletions)
                            }.padding(.top, 14)
                            ForEach(changes.files) { DiffFileCard(file: $0) }
                        }
                    } else { ProgressView("変更を読み込んでいます…") }
                    if let session = connection.transcript?.session {
                        HStack(spacing: 12) {
                            WorkStatus(title: session.state == .running ? "実行中" : session.state == .waiting ? "承認待ち" : "待機中",
                                       waiting: session.state == .waiting, active: session.state != .idle)
                            Text(connection.mac.label).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                .homeColumn().padding(.vertical, 32)
            }
            .refreshable { await load() }
            HomeAction(title: "セッションに戻る", color: HomeStyle.fill, foreground: HomeStyle.ink) { dismiss() }
                .homeColumn().padding(.vertical, 14)
        }
        .piRemotePrivate()
        .task { await load() }
    }

    private func load() async {
        error = nil
        do {
            let result = try await connection.diff()
            guard !Task.isCancelled else { return }
            changes = WorkspaceDiff(result)
        } catch { self.error = PiRemoteFailure.text(error) }
    }
}
