import SwiftUI
import UniformTypeIdentifiers

struct ProjectDetails<Row: View>: View {
    @ObservedObject var model: ChatModel
    let project: Project
    let back: () -> Void
    let edit: () -> Void
    let newChat: () -> Void
    @ViewBuilder let row: (SessionSummary) -> Row

    private var sessions: [SessionSummary] { model.visibleSessions.filter { $0.projectID == project.id } }

    var body: some View {
        VStack(spacing: 0) {
            HomeHeader(title: "プロジェクト") {
                HomeButton(title: "戻る", symbol: "chevron.left", action: back)
            } trailing: {
                HomeButton(title: "プロジェクト設定", symbol: "slider.horizontal.3", action: edit)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 18) {
                        ProjectMark(size: 56)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(project.name).font(.title2.bold())
                            Text("会話 \(sessions.count)件 ・ ファイル \(project.documents.count)件")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 36)
                    Button(action: edit) {
                        VStack(alignment: .leading, spacing: 15) {
                            HStack {
                                Text("このプロジェクトの指示").font(.subheadline.bold())
                                Spacer()
                                Image(systemName: "pencil").foregroundStyle(.secondary)
                            }
                            Text(project.instructions.isEmpty ? "共通の指示を追加" : project.instructions)
                                .font(.subheadline).lineSpacing(6).lineLimit(6).foregroundStyle(.secondary)
                        }
                        .multilineTextAlignment(.leading)
                        .padding(18).background(HomeStyle.panel, in: .rect(cornerRadius: 18))
                    }.buttonStyle(.plain)
                    HStack {
                        Text("ファイル").font(.callout.bold())
                        Spacer()
                        HomeButton(title: "ファイルを管理", symbol: "plus", surrounded: false, action: edit)
                    }.padding(.top, 26)
                    ForEach(project.documents) { document in
                        Button(action: edit) { ProjectFileRow(file: document) }.buttonStyle(.plain)
                    }
                    Text("会話").font(.callout.bold()).padding(.top, 32).padding(.bottom, 12)
                    ForEach(sessions) { row($0) }
                    if let error = model.sessionsError {
                        Text(error).font(.footnote).foregroundStyle(.secondary)
                    }
                    if model.nextSessionOffset != nil {
                        Button("さらに前のチャットを読み込む") { Task { await model.loadOlderSessions() } }
                            .frame(minHeight: 50).disabled(model.isRefreshingSessions)
                    } else if sessions.isEmpty { Text("まだ会話がありません。").font(.callout).foregroundStyle(.secondary) }
                }.homeColumn().padding(.bottom, 18)
            }
            HomeAction(title: "このプロジェクトで新規チャット", symbol: "square.and.pencil", action: newChat)
                .homeColumn().padding(.vertical, 14)
        }
    }
}

private struct ProjectFileRow: View {
    let file: ProjectDocument
    var remove: (() -> Void)?

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "doc.text").font(.title3).foregroundStyle(.secondary).frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(file.name).font(.callout).lineLimit(2).truncationMode(.middle)
                if file.isPDF { Text("テキストを抽出して使用").font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file))
                .font(.footnote).foregroundStyle(.secondary)
            if let remove {
                HomeButton(title: "\(file.name) を外す", symbol: "xmark", surrounded: false, action: remove)
                    .foregroundStyle(.secondary)
            }
        }.frame(minHeight: 54).contentShape(Rectangle())
    }
}

struct ProjectEditor: View {
    @ObservedObject var model: ChatModel
    @State private var draft: Project
    let saved: (Project?) -> Void
    @State private var choosing = false
    @State private var deleting = false
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    init(model: ChatModel, project: Project, saved: @escaping (Project?) -> Void) {
        self.model = model
        _draft = State(initialValue: project)
        self.saved = saved
    }

    private var existing: Bool { model.project(draft.id) != nil }

    var body: some View {
        VStack(spacing: 0) {
            HomeHeader(title: existing ? "プロジェクト設定" : "プロジェクトを作成") {
                HomeButton(title: "戻る", symbol: "chevron.left") { dismiss() }
            } trailing: { EmptyView() }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("プロジェクト名").font(.subheadline.bold()).padding(.top, 32)
                    TextField("プロジェクト名", text: $draft.name)
                        .padding(16).frame(minHeight: 56)
                        .background(HomeStyle.panel, in: .rect(cornerRadius: 16))
                    Text("共通の指示").font(.subheadline.bold()).padding(.top, 26)
                    TextField("このプロジェクトの会話に使う指示", text: $draft.instructions, axis: .vertical)
                        .lineSpacing(6).lineLimit(4...12)
                        .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
                        .padding(16).background(HomeStyle.panel, in: .rect(cornerRadius: 16))
                    Text("このプロジェクトのすべての会話に適用されます。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("ファイル").font(.subheadline.bold()).padding(.top, 28)
                    ForEach(draft.documents) { document in
                        ProjectFileRow(file: document) { draft.documents.removeAll { $0.id == document.id } }
                        Divider().padding(.leading, 42)
                    }
                    HomeAction(title: "ファイルを追加", symbol: "plus", color: HomeStyle.fill, foreground: HomeStyle.ink) {
                        choosing = true
                    }
                    Text("新規チャットの最初のメッセージに添付されます。送信前に外せます。PDF は文字のみを使用します。")
                        .font(.footnote).foregroundStyle(.secondary).lineSpacing(4)
                    if let problem { ComposerNotice(text: problem) { self.problem = nil } }
                    if existing {
                        Button("プロジェクトを削除", role: .destructive) { deleting = true }.frame(minHeight: 44)
                    }
                }.homeColumn().padding(.bottom, 18)
            }
            .scrollDismissesKeyboard(.interactively)
            HomeAction(title: existing ? "変更を保存" : "プロジェクトを作成") {
                draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
                commit()
            }
            .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .homeColumn().padding(.vertical, 14)
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.image, .text, .pdf, .json, .xml, .yaml, .sourceCode, .data],
                      allowsMultipleSelection: true) { result in
            do {
                let files = try result.get().map(ProjectDocument.init)
                guard (draft.documents + files).reduce(0, { $0 + $1.contents.count }) <= AttachmentLoader.maximumTotalBytes
                else { throw AttachmentError.tooLarge }
                draft.documents += files
                problem = nil
            } catch { problem = error.localizedDescription }
        }
        .confirmationDialog("「\(draft.name)」を削除しますか？", isPresented: $deleting, titleVisibility: .visible) {
            Button("削除", role: .destructive) { commit(deleting: true) }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("この端末の指示とファイルを削除します。会話は履歴に残ります。")
        }
    }

    private func commit(deleting: Bool = false) {
        do {
            try model.updateProject(draft, deleting: deleting)
            saved(deleting ? nil : draft)
        } catch {
            problem = "変更を保存できませんでした。\(error.localizedDescription)"
        }
    }
}
