import SwiftUI

/// Group by the actual computer and full path. Two checkouts with the same
/// directory name must never send a request to each other's Mac.
@MainActor
private struct WorkProject: Identifiable {
    struct Key: Hashable {
        let computer: WorkComputer
        let path: String
    }
    let id: Key
    let name: String
    let location: String
    var local: [PiRemoteSession] = []
    var remote: [CloudSession] = []
    var canStart = true

    var updated: Date {
        local.first?.updated ?? (remote.first.flatMap { TachyonAPI.parseDate($0.latest.updatedAt) } ?? .distantPast)
    }
}

struct WorkspaceHome: View {
    let library: PiRemoteLibrary
    let workspace: WorkspaceState
    let voiceEnabled: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var compactFilters = false

    private var cloud: WorkspaceCloud { workspace.cloud }
    private var macs: [PiRemoteMac] {
        library.macs.filter { workspace.filter == nil || workspace.filter == .mac($0.id) }
    }
    private var includesCloud: Bool { workspace.filter == nil || workspace.filter == .cloud }

    private var projects: [WorkProject] {
        var groups: [WorkProject] = []
        for mac in macs {
            guard let connection = library.connections[mac.id] else { continue }
            let folders = Dictionary(grouping: connection.sessions ?? [], by: \.folder)
            for (path, sessions) in folders {
                let name = sessions.first?.folderName ?? path
                let folder = connection.folders.first { $0.path == path }
                let location = mac.label + " · " + (folder?.shortPath ?? (sessions.allSatisfy { $0.bot != nil } ? name : path))
                groups.append(WorkProject(id: .init(computer: .mac(mac.id), path: path),
                                           name: PiRemoteText.line(name), location: PiRemoteText.line(location),
                                           local: sessions.sorted { $0.updatedAt > $1.updatedAt },
                                           canStart: folder != nil && connection.online && connection.supportsAIReview))
            }
        }
        if includesCloud {
            for (url, sessions) in Dictionary(grouping: cloud.sessions, by: { $0.repository ?? "" }) {
                groups.append(WorkProject(id: .init(computer: .cloud, path: url), name: sessions[0].project,
                                          location: "クラウド · " + url.replacingOccurrences(of: "https://github.com/", with: ""),
                                          remote: sessions, canStart: cloud.permissions?.canStart == true && CloudRepository.valid(url)))
            }
        }
        return groups.sorted { ($0.updated, $0.name) > ($1.updated, $1.name) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HomeHeader(title: "Workspace") {
                EmptyView()
            } trailing: {
                HomeButton(title: "コンピュータを管理", symbol: "laptopcomputer", action: manage)
            }
            filterBar.padding(.top, 16)
                .onGeometryChange(for: Bool.self) { $0.size.width < 405 } action: { compactFilters = $0 }
            ScrollView {
                let list = projects
                let repeated = Dictionary(grouping: list, by: \.name)
                LazyVStack(alignment: .leading, spacing: 15) {
                    Text("プロジェクト").font(.subheadline.bold()).padding(.top, 32)
                    ForEach(list) { project in
                        projectGroup(project, disambiguate: (repeated[project.name]?.count ?? 0) > 1)
                    }
                    if list.isEmpty && !cloud.loading && !macs.contains(where: { library.connections[$0.id]?.sessions == nil }) {
                        PiRemoteEmpty(symbol: "folder", title: "まだセッションがありません",
                                      text: "「作業を依頼する」から、コンピュータとプロジェクトを選んでください。")
                    }
                    if includesCloud && cloud.cursor != nil {
                        Button("さらに読み込む") { Task { await cloud.refresh(more: true) } }
                            .disabled(cloud.loading).frame(minHeight: 44)
                    }
                    problems
                }
                .homeColumn().padding(.bottom, 18)
            }
            .refreshable {
                await library.refresh()
                for connection in library.connections.values where connection.online { await connection.refreshSessions() }
                await cloud.refresh()
            }
            .id(workspace.filter)
            .safeAreaBar(edge: .bottom, spacing: 0) { requestBar }
        }
        .onChange(of: library.macs) {
            if case .mac(let id) = workspace.filter, !library.macs.contains(where: { $0.id == id }) {
                workspace.filter = nil
            }
        }
        .task(id: polls) {
            while polls {
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                await cloud.refresh(polling: true)
            }
        }
    }

    /// An open session covers this list and follows its own progress.
    private var polls: Bool {
        switch library.path.last {
        case nil, .mac: phase == .active && includesCloud && cloud.sessions.contains { $0.latest.active }
        default: false
        }
    }

    private func manage() { library.path = [.computers] }

    private var filterBar: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: compactFilters ? 2 : 7) {
                    filter("すべて", nil, nil)
                    if cloud.api != nil { filter("クラウド", "cloud", .cloud) }
                    ForEach(library.macs) { mac in filter(mac.label, "laptopcomputer", .mac(mac.id)) }
                }.padding(.leading, 2)
            }
            if library.enabled {
                HomeButton(title: "Mac を追加", symbol: "plus", surrounded: false) { workspace.pairing = true }
            }
        }
        .homeColumn(inset: 20)
    }

    private func filter(_ name: String, _ icon: String?, _ computer: WorkComputer?) -> some View {
        let selected = workspace.filter == computer
        return Button {
            library.path = []
            workspace.filter = computer
        } label: {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.body) }
                Text(name).font((compactFilters ? Font.footnote : .subheadline).weight(selected ? .semibold : .medium))
            }
            .foregroundStyle(selected ? HomeStyle.ink : HomeStyle.muted)
            .padding(.horizontal, compactFilters ? 8 : 13).frame(minHeight: 44)
            .background(selected ? HomeStyle.fill : .clear, in: Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func projectGroup(_ project: WorkProject, disambiguate: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "folder").font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(project.name).font(.headline).lineLimit(2)
                    if disambiguate { Text(project.location).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if project.canStart {
                    HomeButton(title: "\(project.name) で新しいセッション", symbol: "square.and.pencil", surrounded: false) {
                        workspace.prepare(library, computer: project.id.computer, folder: project.id.path, branch: project.remote.first?.branch)
                    }.foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 44)
            .accessibilityHint(project.location)
            if case .mac(let id) = project.id.computer {
                ForEach(project.local) { session in
                    let title = session.title.isEmpty ? "名前のないセッション" : PiRemoteText.line(session.title)
                    let status = session.state == .waiting ? "承認待ち" : session.state == .running ? "実行中" : nil
                    sessionRow(title, status, waiting: session.state == .waiting, bot: session.bot != nil) {
                        workspace.open(session, host: id, in: library)
                    }
                }
            }
            ForEach(project.remote) { session in
                sessionRow(session.title, session.latest.active ? session.latest.state : nil) {
                    library.path = [.cloud(session.latest.id)]
                }
            }
        }
    }

    private func sessionRow(_ name: String, _ status: String?, waiting: Bool = false,
                            bot: Bool = false, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(.callout).lineLimit(2).multilineTextAlignment(.leading)
                    if bot {
                        Label("Botの依頼", systemImage: "bubble.left.and.text.bubble.right")
                            .font(.footnote).foregroundStyle(.tint)
                    }
                }
                Spacer(minLength: 0)
                if let status {
                    HStack(spacing: 6) {
                        Circle().frame(width: 7, height: 7)
                        Text(status).font(.caption.weight(.medium))
                    }
                    .foregroundStyle(waiting ? .orange : .blue)
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.leading, 34).padding(.trailing, 8)
            .padding(.vertical, typeSize.isAccessibilitySize || bot ? 9 : 0)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var problems: some View {
        if let error = library.error, workspace.filter != .cloud {
            Label(error, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary)
        }
        ForEach(macs) { mac in
            if let connection = library.connections[mac.id] {
                if !connection.online || connection.sessionsError != nil {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(mac.label).font(.headline)
                        PiRemoteStatus(connection: connection)
                        if let error = connection.sessionsError {
                            Button { Task { await connection.refreshSessions() } } label: {
                                Label(error, systemImage: "arrow.clockwise").font(.footnote)
                            }
                        }
                    }
                } else if connection.sessions == nil { ProgressView() }
                else if !connection.supportsAIReview { PiRemoteUpdateNeeded() }
            } else if !library.registered(mac) {
                Button("\(mac.label) の登録が解除されています。登録を確認", action: manage)
            }
        }
        if includesCloud {
            if cloud.loading { ProgressView().frame(maxWidth: .infinity) }
            if let error = cloud.problem {
                Button { Task { await cloud.refresh() } } label: {
                    HomeRow(symbol: "cloud", title: error, detail: "再試行", chevron: false)
                        .padding(14).background(HomeStyle.panel, in: .rect(cornerRadius: 18))
                }.buttonStyle(.plain)
            } else if workspace.filter == .cloud, let permissions = cloud.permissions {
                let running = cloud.sessions.count { $0.latest.active }
                Button(action: manage) {
                    HomeRow(symbol: "cloud", title: running > 0 ? "進行中の作業 \(running)件" : "進行中の作業はありません")
                        .padding(.horizontal, 16)
                        .background(HomeStyle.panel, in: .rect(cornerRadius: 18))
                }.buttonStyle(.plain).padding(.top, 20)
                if !permissions.canStart {
                    Text("このアカウントでは新しいクラウドセッションを開始できません。履歴は引き続き確認できます。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var requestBar: some View {
        let manageOnly = !macs.contains(where: { library.registered($0) && library.enabled }) &&
            (!includesCloud || cloud.permissions?.canStart != true) && !cloud.loading
        return HStack(spacing: 0) {
            if manageOnly {
                Button(action: manage) {
                    Text("コンピュータを管理").font(.callout.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .overlay(alignment: .leading) { HomeIcon(symbol: "cloud", surrounded: false) }
                        .contentShape(Capsule())
                }
            } else {
                HomeButton(title: "新しいセッション", symbol: "plus", surrounded: false) { workspace.prepare(library) }
                Button { workspace.prepare(library) } label: {
                    Text("作業を依頼する").foregroundStyle(.secondary).font(.callout)
                        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                        .padding(.leading, 4)
                        .contentShape(Rectangle())
                }
                if voiceEnabled {
                    HomeButton(title: "音声で依頼する", symbol: "mic", surrounded: false) { workspace.prepare(library, voice: true) }
                } else { Color.clear.frame(width: 44, height: 44) }
            }
        }
        .buttonStyle(.plain).padding(.horizontal, 4)
        .homeSurface(26).homeColumn(inset: 22)
        .padding(.vertical, 8)
    }
}
