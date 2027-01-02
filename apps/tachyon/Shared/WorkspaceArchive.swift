import SwiftUI

/// Archiving and deleting from the lists and the conversations of Workspace. Deleting asks first.
@MainActor @Observable
final class WorkspaceRemoval {
    struct Target {
        let session: PiRemoteSession
        let connection: PiRemoteConnection
        let gone: @MainActor () -> Void
    }

    var deleting: Target?
    var failure: String?

    func run(_ body: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await body()
            } catch PiRemoteFailure.ended {
                return
            } catch {
                failure = Self.text(error)
            }
        }
    }

    static func text(_ error: Error) -> String {
        switch error {
        case PiRemoteFailure.uncertain: "コンピュータに届いたか確認できませんでした。一覧を更新して確かめてください。"
        case PiRemoteFailure.refused("busy", _):
            "作業中の会話と、コンピュータのターミナルで開いている会話は片付けられません。終わってからもう一度お試しください。"
        case is PiRemoteFailure: PiRemoteFailure.text(error)
        default: WorkspaceCloud.message(error)
        }
    }
}

extension View {
    func workspaceRemoval(_ removal: WorkspaceRemoval) -> some View { modifier(WorkspaceRemovalAlerts(removal: removal)) }
}

private struct WorkspaceRemovalAlerts: ViewModifier {
    @Bindable var removal: WorkspaceRemoval

    func body(content: Content) -> some View {
        content
            .alert("「\(removal.deleting.map { PiRemoteText.line($0.session.title) } ?? "")」を削除しますか？", isPresented: Binding(
                get: { removal.deleting != nil }, set: { if !$0 { removal.deleting = nil } }
            ), presenting: removal.deleting) { target in
                Button("削除", role: .destructive) {
                    removal.run {
                        try await target.connection.delete(target.session.id)
                        target.gone()
                    }
                }
                Button("キャンセル", role: .cancel) {}
            } message: { _ in
                Text("コンピュータに保存された会話の記録を消します。元に戻せません。作業フォルダやコードは消えません。")
            }
            .alert("操作できませんでした", isPresented: Binding(
                get: { removal.failure != nil }, set: { if !$0 { removal.failure = nil } }
            )) {
                Button("閉じる", role: .cancel) {}
            } message: { Text(removal.failure ?? "") }
    }
}

struct MacSessionMenu: View {
    let session: PiRemoteSession
    let connection: PiRemoteConnection
    let archived: Bool
    let removal: WorkspaceRemoval
    /// Called once the session was archived or deleted.
    var gone: @MainActor () -> Void = {}

    var body: some View {
        if connection.supportsArchive {
            Button(archived ? "一覧に戻す" : "アーカイブ", systemImage: archived ? "tray.and.arrow.up" : "archivebox") {
                removal.run {
                    try await connection.setArchived(!archived, session.id)
                    if !archived { gone() }
                }
            }
            .disabled(!connection.online || (!archived && session.state != .idle))
            // The worker on the Mac goes on using the conversation of a Bot.
            if session.bot == nil {
                Button("削除", systemImage: "trash", role: .destructive) {
                    removal.deleting = .init(session: session, connection: connection, gone: gone)
                }
                .disabled(!connection.online || session.state != .idle || session.inTerminal)
            }
        } else {
            Button("コンピュータの pi-remote を更新すると、削除とアーカイブができます", systemImage: "arrow.down.circle") {}.disabled(true)
        }
    }
}

struct CloudSessionMenu: View {
    let session: CloudSession
    let cloud: WorkspaceCloud
    let removal: WorkspaceRemoval
    var gone: @MainActor () -> Void = {}

    var body: some View {
        Button(cloud.archived ? "一覧に戻す" : "アーカイブ",
               systemImage: cloud.archived ? "tray.and.arrow.up" : "archivebox") {
            removal.run { try await cloud.move(session, moved: gone) }
        }
        .disabled(session.latest.active)
    }
}

/// The same actions as a long press in the list, in the header of a conversation.
struct SessionMenuButton<Actions: View>: View {
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        Menu { actions() } label: { HomeIcon(symbol: "ellipsis") }
            .plainMenu()
            #if os(iOS)
            .buttonStyle(.plain)
            #else
            .help("会話の操作")
            #endif
            .accessibilityLabel("会話の操作")
    }
}

struct WorkspaceArchive: View {
    let library: PiRemoteLibrary
    let workspace: WorkspaceState
    @State private var removal = WorkspaceRemoval()
    @State private var problems: [String: String] = [:]

    private var cloud: WorkspaceCloud { workspace.archivedCloud }
    private var macs: [(mac: PiRemoteMac, connection: PiRemoteConnection)] {
        library.macs.compactMap { mac in
            library.connections[mac.id].flatMap { $0.online && $0.supportsArchive ? (mac, $0) : nil }
        }
    }
    private var loading: Bool {
        cloud.loading || macs.contains { $0.connection.archived == nil && problems[$0.mac.id] == nil }
    }
    private var isEmpty: Bool {
        cloud.sessions.isEmpty && macs.allSatisfy { $0.connection.archived?.isEmpty != false }
    }

    var body: some View {
        VStack(spacing: 0) {
            HomeHeader(title: "アーカイブ済み") {
                HomeButton(title: "Workspace に戻る", symbol: "chevron.left") { library.path = [] }
            } trailing: { EmptyView() }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 15) {
                    ForEach(macs, id: \.mac.id) { entry in
                        let sessions = entry.connection.archived ?? []
                        if !sessions.isEmpty { heading(entry.mac.label, "laptopcomputer") }
                        ForEach(sessions) { session in
                            row(session.title.isEmpty ? "名前のないセッション" : PiRemoteText.line(session.title),
                                PiRemoteText.line(session.folderName)) {
                                workspace.open(session, host: entry.mac.id, in: library)
                            } restore: {
                                try await entry.connection.setArchived(false, session.id)
                            }
                            .contextMenu {
                                MacSessionMenu(session: session, connection: entry.connection, archived: true, removal: removal)
                            }
                        }
                        if let problem = problems[entry.mac.id] { note(problem) }
                    }
                    if !cloud.sessions.isEmpty { heading("クラウド", "cloud") }
                    ForEach(cloud.sessions) { session in
                        row(session.title, session.project, restore: {
                            try await cloud.move(session)
                            // The list under this screen only refreshes by itself while work runs.
                            await workspace.cloud.refresh()
                        })
                    }
                    if cloud.cursor != nil {
                        Button("さらに読み込む") { Task { await cloud.refresh(more: true) } }
                            .disabled(cloud.loading).frame(minHeight: ChatLayout.target)
                    }
                    if let problem = cloud.problem { note(problem) }
                    if loading { ProgressView().frame(maxWidth: .infinity).padding(.top, 24) }
                    else if isEmpty {
                        PiRemoteEmpty(symbol: "archivebox", title: "アーカイブした会話はありません",
                                      text: "Workspace の一覧で会話を\(ThisDevice.hold)するか、会話の右上の「…」から、アーカイブや削除ができます。")
                            .padding(.top, 24)
                    }
                }
                .homeColumn().padding(.vertical, 18)
            }
            .refreshable { await reload() }
        }
        .workspaceRemoval(removal)
        .task(id: macs.map(\.mac.id)) { await loadMacs() }
        .task { if cloud.api != nil { await cloud.refresh() } }
    }

    private func reload() async {
        await loadMacs()
        if cloud.api != nil { await cloud.refresh() }
    }

    private func loadMacs() async {
        for entry in macs {
            do {
                try await entry.connection.refreshArchive()
                problems[entry.mac.id] = nil
            } catch {
                if !Task.isCancelled { problems[entry.mac.id] = WorkspaceRemoval.text(error) }
            }
        }
    }

    private func heading(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.subheadline.bold()).padding(.top, 12)
            .accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary)
    }

    /// A cloud session has to be restored before it can be opened.
    private func row(_ title: String, _ detail: String, open: (() -> Void)? = nil,
                     restore: @escaping @MainActor () async throws -> Void) -> some View {
        let text = VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).lineLimit(2).multilineTextAlignment(.leading)
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .contentShape(Rectangle())
        return HStack(spacing: 10) {
            if let open { Button(action: open) { text }.buttonStyle(.plain) } else { text }
            Button("戻す") { removal.run(restore) }
                .font(.subheadline.weight(.medium)).buttonStyle(.bordered)
                .frame(minWidth: ChatLayout.target, minHeight: ChatLayout.target)
                .accessibilityLabel("\(title) を一覧に戻す")
        }
    }
}
