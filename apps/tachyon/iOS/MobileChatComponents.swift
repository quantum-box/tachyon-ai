import SwiftUI

extension String {
    var mobileModelName: String {
        let name = hasPrefix("Claude ") ? String(dropFirst(7)) : self
        return name.replacingOccurrences(of: "Anthropic: Claude ", with: "")
    }
}

struct MobileWelcome: View {
    let project: Project?
    let fileCount: Int
    @ScaledMetric(relativeTo: .title2) private var titleSize: CGFloat = 22
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                if let project {
                    ProjectMark(size: 62)
                    Text("プロジェクトで相談する").font(.title2.bold())
                    Text(description(for: project))
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    ChatMark(size: height == .compact || typeSize.isAccessibilitySize ? 48 : 64)
                    Text("何をお手伝いしましょうか？").font(.system(size: titleSize, weight: .bold))
                }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 20)
            .padding(.bottom, height == .compact ? 0 : 52)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .defaultScrollAnchor(.center, for: .alignment)
    }

    private func description(for project: Project) -> String {
        var context: [String] = []
        if !project.agentInstructions.isEmpty { context.append("共通の指示") }
        if fileCount > 0 { context.append("\(fileCount)件のファイル") }
        return context.isEmpty ? "「\(project.name)」の新しいチャットです。" : context.joined(separator: "と") + "を使います。"
    }
}

struct ProjectMark: View {
    let size: CGFloat
    var body: some View {
        Image(systemName: "folder")
            .font(.system(size: min(25, size * 0.47), weight: .medium))
            .foregroundStyle(.blue)
            .frame(width: size, height: size)
            .background(.blue.opacity(0.10), in: Circle())
            .accessibilityHidden(true)
    }
}

/// A single picker for Chat, settings and Bot configuration. The editor
/// chooses from its allowed models without changing the active Chat model.
struct MobileModelPicker: View {
    @ObservedObject var model: ChatModel
    @Environment(\.dismiss) private var dismiss
    @State private var preferences = false

    var body: some View {
        ModelChoices(models: model.visibleModels, selected: model.selectedModel,
                     choose: { model.selectedModel = $0 },
                     configure: { preferences = true },
                     reload: { await model.refreshModels() })
            .sheet(isPresented: $preferences) {
                NavigationStack {
                    Form { ModelsPane(model: model) }
                        .navigationTitle("表示するモデル").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完了") { preferences = false } } }
                }
            }
            .task { if model.models.isEmpty { await model.refreshModels() } }
    }
}

struct ModelChoices: View {
    let models: [ModelInfo]
    let selected: String?
    let choose: (String) -> Void
    var configure: (() -> Void)?
    var reload: (() async -> Void)?
    var allowDefault = false
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var matching: [ModelInfo] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return models.filter { search.isEmpty || "\($0.name) \($0.id) \($0.provider)".localizedStandardContains(search) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HomeHeader(title: "モデルを選択") {
                if let configure {
                    HomeButton(title: "表示するモデルを選ぶ", symbol: "slider.horizontal.3", action: configure)
                }
            } trailing: {
                HomeButton(title: "閉じる", symbol: "xmark") { dismiss() }
            }.padding(.top, 22)
            HomeSearch(placeholder: "モデルを検索", query: $query)
                .homeColumn().padding(.top, 20)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Text("利用できるモデル").font(.subheadline.bold()).padding(.top, 34).padding(.bottom, 8)
                    if allowDefault && query.isEmpty {
                        row(id: "", title: "既定のモデル", detail: "サービスの設定を使います")
                    }
                    ForEach(matching) { item in
                        row(id: item.id, title: item.name.mobileModelName, detail: description(item))
                    }
                    if matching.isEmpty {
                        if !query.isEmpty { ContentUnavailableView.search(text: query) }
                        else if let reload {
                            Text("利用できるモデルを再読み込みするか、表示設定を確認してください。")
                                .font(.callout).foregroundStyle(.secondary)
                            Button("モデルを再読み込み") { Task { await reload() } }
                        }
                    }
                    if !allowDefault {
                        Text("選んだモデルは、次のメッセージから使われます。")
                            .font(.footnote).foregroundStyle(.secondary).padding(.top, 16)
                    }
                }.homeColumn(inset: 20).padding(.bottom, 18)
            }
            .scrollDismissesKeyboard(.interactively)
            HomeAction(title: "完了") { dismiss() }.homeColumn().padding(.vertical, 14)
        }
        .presentationDragIndicator(.visible)
    }

    private func description(_ model: ModelInfo) -> String {
        let lower = model.name.lowercased()
        if lower.contains("sonnet") { return "文章の作成や複雑な相談に" }
        if lower.contains("haiku") { return "短い質問やすばやい要約に" }
        return model.provider.isEmpty ? model.id : model.provider
    }

    private func row(id: String, title: String, detail: String) -> some View {
        let active = (selected ?? "") == id
        return Button {
            choose(id)
            dismiss()
        } label: {
            HStack(spacing: 16) {
                Image(systemName: title.lowercased().contains("haiku") ? "waveform" : "sparkle")
                    .font(.title3).frame(width: 26)
                VStack(alignment: .leading, spacing: 7) {
                    Text(title).font(.headline)
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                if active { Image(systemName: "checkmark.circle.fill").font(.title2) }
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 18).padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 82)
            .background(active ? HomeStyle.fill : .clear, in: .rect(cornerRadius: 20))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }
}
