import AppKit
import Observation
import SwiftUI
import WebKit

/// An artifact open in the side pane: one of its versions, running in a sandbox of its own.
@MainActor
@Observable
final class ArtifactTab {
    private(set) var artifact: Artifact
    private(set) var shown: Artifact.Version
    private(set) var sandbox: ArtifactSandbox?
    /// What the shown page ran into while loading.
    private(set) var problems: [String] = []
    private(set) var isLoading = false
    /// Tells a load that a later one took its place.
    @ObservationIgnored private var loadID = 0

    init(artifact: Artifact, version: Int) {
        self.artifact = artifact
        shown = artifact.version(version) ?? artifact.latest
    }

    /// Runs a version from the start: every load gets a new sandbox, so nothing the page
    /// kept or changed is left.
    @discardableResult
    func show(_ artifact: Artifact, version: Int) async -> [String] {
        loadID += 1
        let id = loadID
        self.artifact = artifact
        shown = artifact.version(version) ?? artifact.latest
        problems = []
        isLoading = true
        var found: [String]
        do {
            let sandbox = try await ArtifactSandbox(html: shown.html)
            guard id == loadID else { return [] }
            self.sandbox = sandbox
            found = await sandbox.load()
        } catch {
            found = ["The page could not be shown: \(error.localizedDescription)"]
            if id == loadID { sandbox = nil }
        }
        guard id == loadID else { return found }
        problems = found
        isLoading = false
        return found
    }
}

/// What an artifact's tab asks of the chat beside it.
struct ArtifactActions {
    /// Whether the agent can be asked right now.
    let canAsk: Bool
    /// Sends a message at once.
    let ask: (String) -> Void
    /// Puts a message into the input field, for the user to look at and send.
    let suggest: (String) -> Void
    let library: () -> LibraryAPI
}

struct ArtifactView: View {
    let tab: ArtifactTab
    let actions: ArtifactActions?
    @State private var placing = false

    var body: some View {
        VStack(spacing: 0) {
            bar
            Divider()
            if !tab.problems.isEmpty { problemBanner }
            // As with web tabs, the page's own size must not reach the window's layout.
            Color.clear
                .overlay {
                    if let sandbox = tab.sandbox {
                        WebView(sandbox.page).id(ObjectIdentifier(sandbox))
                    }
                }
                .clipped()
                .overlay { if tab.isLoading { ProgressView().controlSize(.small) } }
        }
        .sheet(isPresented: $placing) {
            if let actions {
                PlaceInLibrarySheet(version: tab.shown, library: actions.library())
            }
        }
    }

    private var bar: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(tab.artifact.versions.reversed(), id: \.number) { version in
                    Button {
                        show(version.number)
                    } label: {
                        let name = Self.name(of: version, in: tab.artifact)
                        if version.number == tab.shown.number {
                            Label(name, systemImage: "checkmark")
                        } else {
                            Text(name)
                        }
                    }
                }
            } label: {
                Text("版\(tab.shown.number)")
            }
            .fixedSize()
            .help("版を選ぶ")

            if tab.shown.number != tab.artifact.latest.number, let actions {
                // The agent does it, so that it knows which version it changes next.
                Button("この版に戻す") {
                    actions.ask("「\(tab.shown.title)」を版\(tab.shown.number)に戻して。")
                }
                .disabled(!actions.canAsk)
                .help("版\(tab.shown.number)の内容を、新しい版として出します。今の版も残ります。")
            }
            Spacer()
            Button { show(tab.shown.number) } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("最初から動かし直す")
            if actions != nil {
                Button("Library に置く…") { placing = true }
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var problemBanner: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text("この画面は、開くときに問題が出ました。")
                .help(tab.problems.joined(separator: "\n"))
            Spacer()
            if let actions {
                Button("直してもらう") {
                    actions.suggest("「\(tab.shown.title)」の版\(tab.shown.number)で、次の問題が出ています。直してください。\n"
                        + tab.problems.map { "- " + $0 }.joined(separator: "\n"))
                }
            }
        }
        .font(.callout)
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.orange.opacity(0.10))
    }

    private func show(_ number: Int) {
        Task { await tab.show(tab.artifact, version: number) }
    }

    private static func name(of version: Artifact.Version, in artifact: Artifact) -> String {
        var name = "版\(version.number)"
        if version.number == artifact.latest.number { name += " (最新)" }
        if let source = version.restoredFrom { name += " 版\(source)に戻したもの" }
        return name
    }
}

/// Puts the shown version into a Library repository, where others can open it.
private struct PlaceInLibrarySheet: View {
    let version: Artifact.Version
    let library: LibraryAPI
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var repositories: [LibraryRepository]?
    @State private var selected: LibraryRepository.ID?
    @State private var isPlacing = false
    @State private var placed: URL?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("版\(version.number)を Library に置く").font(.headline)
            if let placed {
                Text("置きました。この先で直しても、置いたものは変わりません。")
                Link(placed.absoluteString, destination: placed).lineLimit(1).truncationMode(.middle)
            } else {
                form
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            buttons
        }
        .padding(20)
        .frame(width: 420)
        .task { await loadRepositories() }
    }

    @ViewBuilder private var form: some View {
        TextField("名前", text: $title)
        if let repositories {
            Picker("リポジトリ", selection: $selected) {
                Text("選んでください").tag(LibraryRepository.ID?.none)
                ForEach(repositories) { repository in
                    Text(repository.isPublic ? "\(repository.name) (公開)" : repository.name)
                        .tag(Optional(repository.id))
                }
            }
            if repository?.isPublic == true {
                Label("公開のリポジトリです。置くと、誰でも見られるようになります。", systemImage: "globe")
                    .foregroundStyle(.orange)
            } else if repository != nil {
                Text("このリポジトリを見られる人が開けます。").foregroundStyle(.secondary)
            }
        } else if problem == nil {
            ProgressView("リポジトリを読み込み中…").controlSize(.small)
        }
    }

    private var buttons: some View {
        HStack {
            Spacer()
            if let placed {
                Button("リンクをコピー") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(placed.absoluteString, forType: .string)
                }
                Button("閉じる") { dismiss() }.keyboardShortcut(.defaultAction)
            } else {
                Button("やめる", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(repository?.isPublic == true ? "公開で置く" : "置く") { Task { await place() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(repository == nil || isPlacing || trimmedTitle.isEmpty)
            }
        }
    }

    private var repository: LibraryRepository? { repositories?.first { $0.id == selected } }
    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func loadRepositories() async {
        title = version.title
        do {
            repositories = try await library.repositories()
        } catch {
            problem = ChatErrorMessage.describe(error)
        }
    }

    private func place() async {
        guard let repository, !isPlacing else { return }
        isPlacing = true
        problem = nil
        do {
            placed = try await library.place(title: trimmedTitle, html: version.html, in: repository)
        } catch {
            problem = ChatErrorMessage.describe(error)
        }
        isPlacing = false
    }
}
