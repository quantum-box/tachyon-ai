import SwiftUI

/// The chat window's sidebar: pinned conversations, one section per project, then the
/// rest. Right-click a conversation to pin, rename or delete it.
struct ConversationList: View {
    @ObservedObject var model: ChatModel
    /// Starts a new chat in a project (nil: none) and focuses the message field.
    let startNewChat: (String?) -> Void

    let resume: (ChatDrafts.Unsent) -> Void
    let openSettings: () -> Void
    @State private var editingProject: Project?
    @State private var deletingProject: Project?

    var body: some View {
        ConversationHistory(model: model, projects: model.projects, open: model.select, resume: resume) { project in
            projectHeader(project)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    editingProject = Project(name: "")
                } label: {
                    Label("新規プロジェクト", systemImage: "folder.badge.plus")
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                Button(action: openSettings) {
                    Label("設定", systemImage: "gearshape")
                        .labelStyle(.iconOnly)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .help("設定 (⌘,)")
            }
            .buttonStyle(.plain)
            .font(.body)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
        }
        .sheet(item: $editingProject) { project in
            ProjectEditor(project: project) { saved in
                let isNew = model.project(saved.id) == nil
                model.saveProject(saved)
                if isNew { startNewChat(saved.id) }
            }
        }
        .confirmationDialog(
            "プロジェクト「\(deletingProject?.name ?? "")」を削除しますか？",
            isPresented: Binding(get: { deletingProject != nil }, set: { if !$0 { deletingProject = nil } }),
            titleVisibility: .visible
        ) {
            Button("削除", role: .destructive) {
                if let project = deletingProject { model.deleteProject(project.id) }
                deletingProject = nil
            }
            Button("キャンセル", role: .cancel) { deletingProject = nil }
        } message: {
            Text("プロジェクトの設定だけを消します。会話は消えずに「最近のチャット」へ移り、フォルダの中身もそのままです。")
        }
    }

    private func projectHeader(_ project: Project) -> some View {
        HStack(spacing: 6) {
            Image(systemName: project.folderPath == nil ? "folder" : "folder.fill")
                .foregroundStyle(.tint)
            Text(project.name).lineLimit(1).foregroundStyle(.primary)
            Spacer(minLength: 0)
            Button {
                startNewChat(project.id)
            } label: {
                Image(systemName: "plus").frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("\(project.name) の新規チャット")
            .help("このプロジェクトで新規チャット")
            Menu {
                Button("このプロジェクトで新規チャット") { startNewChat(project.id) }
                Button("プロジェクトを編集…") { editingProject = project }
                Divider()
                Button("プロジェクトを削除…", role: .destructive) { deletingProject = project }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("\(project.name) の操作")
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .help(project.folderPath ?? project.name)
        .contextMenu {
            Button("このプロジェクトで新規チャット") { startNewChat(project.id) }
            Button("プロジェクトを編集…") { editingProject = project }
            Divider()
            Button("プロジェクトを削除…", role: .destructive) { deletingProject = project }
        }
    }
}
