import SwiftUI

/// Where the sessions of a project run. A new one starts in exactly one of
/// them, because two checkouts must never get each other's requests.
private struct WorkPlace {
    let computer: WorkComputer
    /// The full folder on a computer, or the address of a repository.
    let path: String
    let name: String
    let repository: String?
    let label: String
    let location: String
    var branch: String?
    var worktree = false
    let canStart: Bool
    let rows: [WorkRow]

    /// Left by scripts and checks. One that is working stays with the others.
    var temporary: Bool { WorkspaceFolder.temporary(path) && !rows.contains(where: \.active) }
    var updated: Date { rows.first?.updated ?? .distantPast }
}

private struct WorkRow: Identifiable {
    enum Session { case local(PiRemoteSession, mac: String), cloud(CloudSession) }
    let session: Session
    let updated: Date
    /// The computer, shown when a project runs in several.
    let label: String

    var id: String {
        switch session {
        case .local(let session, let mac): mac + "\n" + session.id
        case .cloud(let session): "cloud\n" + session.id
        }
    }
    var agent: WorkAgent? {
        switch session {
        case .local(let session, _): WorkAgent(session.agent ?? "pi")
        case .cloud(let session): session.latest.agent.flatMap { WorkAgent($0) }
        }
    }
    var worktree: Bool {
        if case .local(let session, _) = session { session.worktree == true } else { false }
    }
    var active: Bool {
        switch session {
        case .local(let session, _): session.state != .idle
        case .cloud(let session): session.latest.active
        }
    }
}

/// One repository, whichever folders and computers work on it.
private struct WorkProject: Identifiable {
    let id: String
    let places: [WorkPlace]
    let rows: [WorkRow]

    init(id: String, places: [WorkPlace]) {
        self.id = id
        self.places = places.sorted { ($0.updated, $0.path) > ($1.updated, $1.path) }
        rows = places.flatMap(\.rows).sorted { ($0.updated, $0.id) > ($1.updated, $1.id) }
    }

    private var repository: [Substring]? {
        places.lazy.compactMap(\.repository).first { !$0.isEmpty }?.split(separator: "/")
    }
    var name: String { PiRemoteText.line(repository?.last.map(String.init) ?? places[0].name) }
    var owner: String? { repository.map { PiRemoteText.line($0.dropLast().joined(separator: "/")) } }
    var location: String { places.map(\.location).joined(separator: "、") }
    var computers: Set<WorkComputer> { Set(places.map(\.computer)) }
    /// The one used last, and a worktree only without another. The next screen can switch to another.
    var start: WorkPlace? { places.first { $0.canStart && !$0.worktree } ?? places.first(where: \.canStart) }
    var updated: Date { rows.first?.updated ?? .distantPast }
}

struct WorkspaceHome: View {
    let library: PiRemoteLibrary
    let workspace: WorkspaceState
    let voiceEnabled: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var compactFilters = false
    /// Projects that show every session, and whether the temporary folders do.
    @State private var expanded: Set<String> = []
    @State private var showsTemporary = false
    @State private var closed = Preferences.closedProjects
    /// Sessions of a project before "もっと見る".
    private static let few = 5
    #if os(macOS)
    @State private var search = ""
    #endif
    @State private var removal = WorkspaceRemoval()

    private var cloud: WorkspaceCloud { workspace.cloud }
    private var macs: [PiRemoteMac] {
        library.macs.filter { workspace.filter == nil || workspace.filter == .mac($0.id) }
    }
    private var includesCloud: Bool { workspace.filter == nil || workspace.filter == .cloud }

    private var places: [WorkPlace] {
        var places: [WorkPlace] = []
        for mac in macs {
            guard let connection = library.connections[mac.id] else { continue }
            let label = PiRemoteText.line(mac.label)
            for (path, sessions) in Dictionary(grouping: connection.sessions ?? [], by: \.folder) {
                let name = sessions.first?.folderName ?? path
                let folder = connection.folders.first { $0.path == path }
                let location = mac.label + " · " + (folder?.shortPath ?? (sessions.allSatisfy { $0.bot != nil } ? name : path))
                places.append(WorkPlace(computer: .mac(mac.id), path: path, name: name,
                                        repository: sessions.lazy.compactMap(\.repository).first,
                                        label: label, location: PiRemoteText.line(location),
                                        worktree: sessions.contains { $0.worktree == true },
                                        canStart: folder != nil && connection.online && connection.supportsAIReview,
                                        rows: sessions.sorted { $0.updatedAt > $1.updatedAt }
                                            .map { WorkRow(session: .local($0, mac: mac.id), updated: $0.updated, label: label) }))
            }
        }
        if includesCloud {
            for (url, sessions) in Dictionary(grouping: cloud.sessions, by: { $0.repository ?? "" }) {
                let repository = WorkspaceFolder.repository(url)
                places.append(WorkPlace(computer: .cloud, path: url, name: sessions[0].project, repository: repository,
                                        label: "クラウド", location: PiRemoteText.line("クラウド · " + repository),
                                        branch: sessions.first?.branch,
                                        canStart: cloud.permissions?.canStart == true && CloudRepository.valid(url),
                                        rows: sessions.map {
                                            WorkRow(session: .cloud($0),
                                                    updated: TachyonAPI.parseDate($0.latest.updatedAt) ?? .distantPast, label: "クラウド")
                                        }))
            }
        }
        return places
    }

    private func projects(_ places: [WorkPlace]) -> [WorkProject] {
        let keys = WorkspaceFolder.groups(places.map { place in
            .init(computer: "\(place.computer)", path: place.path, name: place.name, repository: place.repository)
        })
        return Dictionary(grouping: zip(keys, places), by: \.0)
            .map { WorkProject(id: $0, places: $1.map(\.1)) }
            .sorted { ($0.updated, $0.name) > ($1.updated, $1.name) }
    }

    var body: some View {
        overview
            .workspaceRemoval(removal)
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

    #if os(macOS)
    /// The sidebar of a window: a list of the system, as in Notes and Mail.
    private var overview: some View {
        let places = self.places
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let list = projects(places.filter { !$0.temporary })
        let temporary = places.filter(\.temporary).sorted { $0.updated > $1.updated }
            .map { WorkProject(id: "temporary\n\($0.computer)\n\($0.path)", places: [$0]) }
        let named = Dictionary(grouping: list, by: \.name)
        return List(selection: selection(places.flatMap(\.rows))) {
            Section("プロジェクト") {
                ForEach(list.filter { found($0, query) }) { project in
                    group(project, note: note(project, among: named[project.name] ?? []), query: query)
                }
                if places.isEmpty && !cloud.loading && !macs.contains(where: { library.connections[$0.id]?.sessions == nil }) {
                    Text("まだセッションがありません").foregroundStyle(.secondary)
                }
                if includesCloud && cloud.cursor != nil {
                    Button("さらに読み込む") { Task { await cloud.refresh(more: true) } }
                        .buttonStyle(.link).disabled(cloud.loading)
                }
            }
            let scratch = temporary.filter { found($0, query) }
            if !scratch.isEmpty {
                // A search opens it, so that nothing found stays hidden.
                Section("一時フォルダ", isExpanded: Binding(get: { showsTemporary || !query.isEmpty }, set: { showsTemporary = $0 })) {
                    ForEach(scratch) { group($0, note: nil, query: query) }
                }
            }
            Section { problems }
        }
        .listStyle(.sidebar)
        // The glass of the sidebar shows behind the list as behind its bars.
        .scrollContentBackground(.hidden)
        .sidebarSearch($search, prompt: "会話を検索")
        .overlay {
            if !query.isEmpty && !places.isEmpty && !(list + temporary).contains(where: { found($0, query) }) {
                ContentUnavailableView.search(text: query)
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) { footer }
    }

    private func matches(_ row: WorkRow, _ query: String) -> Bool {
        query.isEmpty || title(row).localizedStandardContains(query)
    }

    private func found(_ project: WorkProject, _ query: String) -> Bool {
        query.isEmpty || project.name.localizedStandardContains(query) || project.rows.contains { matches($0, query) }
    }

    private func title(_ row: WorkRow) -> String {
        switch row.session {
        case .local(let session, _): session.title.isEmpty ? "名前のないセッション" : PiRemoteText.line(session.title)
        case .cloud(let session): session.title
        }
    }

    private func mark(_ row: WorkRow) -> Mark? {
        switch row.session {
        case .local(let session, _):
            session.state == .waiting ? .waiting : session.state == .running ? .running("実行中") : session.bot != nil ? .bot : nil
        case .cloud(let session):
            session.latest.active ? .running(session.latest.state) : session.latest.status == "failed" ? .failed : nil
        }
    }

    private func selection(_ rows: [WorkRow]) -> Binding<String?> {
        Binding {
            if let openCloud { return "cloud\n" + openCloud }
            guard library.path.count == 2, case .mac(let host) = library.path[0], case .session(let id) = library.path[1] else { return nil }
            return host + "\n" + id
        } set: { picked in
            guard let row = rows.first(where: { $0.id == picked }) else { return }
            switch row.session {
            case .local(let session, let host): workspace.open(session, host: host, in: library)
            case .cloud(let session): library.path = [.cloud(session.latest.id)]
            }
        }
    }

    private func group(_ project: WorkProject, note: String?, query: String) -> some View {
        let byName = !query.isEmpty && project.name.localizedStandardContains(query)
        let all = expanded.contains(project.id) || !query.isEmpty
        let listed = byName ? project.rows : project.rows.filter { matches($0, query) }
        // A session that is working is never behind "もっと見る".
        let rows = listed.enumerated().filter { all || $0.offset < Self.few || $0.element.active }.map(\.element)
        let hidden = listed.count - rows.count
        let several = project.computers.count > 1
        let open = Binding(get: { !query.isEmpty || !closed.contains(project.id) },
                           set: { if query.isEmpty, $0 == closed.contains(project.id) { toggle(project) } })
        return DisclosureGroup(isExpanded: open) {
            ForEach(rows) { row in sidebarRow(row, place: several ? row.label : nil).tag(row.id) }
            if query.isEmpty && (hidden > 0 || (all && project.rows.count > Self.few)) {
                Button(all ? "少なく表示" : "もっと見る") {
                    withAnimation { if all { expanded.remove(project.id) } else { expanded.insert(project.id) } }
                }
                .buttonStyle(.plain).font(.callout).foregroundStyle(.secondary)
                .accessibilityLabel(all ? "\(project.name) を少なく表示" : "\(project.name) をもっと見る、残り\(hidden)件")
            }
        } label: {
            WorkProjectLabel(name: project.name, note: note,
                             start: project.start.map { place in
                                 { workspace.prepare(library, computer: place.computer, folder: place.path, branch: place.branch) }
                             }) {
                if !open.wrappedValue, let mark = foldedMark(project) { icon(mark) }
            }
            .contentShape(Rectangle())
            .onTapGesture { withAnimation { open.wrappedValue.toggle() } }
            .help(project.location)
            .contextMenu {
                if let place = project.start {
                    Button("新しいセッション") {
                        workspace.prepare(library, computer: place.computer, folder: place.path, branch: place.branch)
                    }
                }
            }
        }
    }

    private func sidebarRow(_ row: WorkRow, place: String?) -> some View {
        let mark = mark(row)
        return Label {
            HStack(spacing: 5) {
                Text(title(row)).lineLimit(1)
                if row.worktree { WorktreeMark() }
                Spacer(minLength: 0)
                if let place { placeLabel(place).frame(maxWidth: 80, alignment: .trailing) }
                if let mark { icon(mark).imageScale(.small).help(mark.label) }
            }
        } icon: {
            if let agent = row.agent {
                Image(agent.icon).resizable().scaledToFit().frame(width: 13, height: 13)
                    .foregroundStyle(.secondary).help(agent.name)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title(row))
        .accessibilityValue([mark?.label, row.worktree ? "worktree" : nil, row.agent?.name, place].compactMap { $0 }.joined(separator: "、"))
        .contextMenu {
            switch row.session {
            case .local(let session, let id):
                if let connection = library.connections[id] {
                    MacSessionMenu(session: session, connection: connection, archived: false, removal: removal)
                }
            case .cloud(let session): CloudSessionMenu(session: session, cloud: cloud, removal: removal)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 4) {
            Menu {
                Picker("表示するコンピュータ", selection: Binding(get: { workspace.filter }, set: { workspace.filter = $0 })) {
                    Text("すべて").tag(WorkComputer?.none)
                    if cloud.api != nil { Label("クラウド", systemImage: "cloud").tag(WorkComputer?.some(.cloud)) }
                    ForEach(library.macs) { mac in
                        Label(mac.label, systemImage: "laptopcomputer").tag(WorkComputer?.some(.mac(mac.id)))
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label(filterName ?? "すべて", systemImage: workspace.filter == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    .foregroundStyle(workspace.filter == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
            }
            .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize()
            .help("表示するコンピュータ")
            Spacer(minLength: 0)
            HomeButton(title: "更新 (⌘R)", symbol: "arrow.clockwise") { Task { await refresh() } }
                .keyboardShortcut("r", modifiers: .command)
            if cloud.permissions != nil || library.connections.values.contains(where: \.supportsArchive) {
                HomeButton(title: "アーカイブ済み", symbol: "archivebox") { library.path = [.archive] }
            }
            if library.connections.values.contains(where: \.supportsAllowAlways) {
                HomeButton(title: WorkspaceAllowed.title, symbol: "shield") { library.path = [.allowed] }
            }
            if library.connections.values.contains(where: \.supportsUsage) {
                HomeButton(title: WorkspaceUsage.title, symbol: "chart.bar") { library.path = [.usage] }
            }
            HomeButton(title: "コンピュータを管理", symbol: "laptopcomputer", action: manage)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    private var filterName: String? {
        switch workspace.filter {
        case nil: nil
        case .cloud: "クラウド"
        case .mac(let id): library.macs.first { $0.id == id }.map { PiRemoteText.line($0.label, limit: 18) }
        }
    }
    #else
    private var overview: some View {
        VStack(spacing: 0) {
            HomeHeader(title: "Workspace") {
                EmptyView()
            } trailing: {
                HomeButton(title: "コンピュータを管理", symbol: "laptopcomputer", action: manage)
            }
            filterBar.padding(.top, 16)
                .onGeometryChange(for: Bool.self) { $0.size.width < 405 } action: { compactFilters = $0 }
            ScrollView {
                let places = self.places
                let list = projects(places.filter { !$0.temporary })
                // A folder of its own each, as they say nothing about a project.
                let temporary = places.filter(\.temporary).sorted { $0.updated > $1.updated }
                    .map { WorkProject(id: "temporary\n\($0.computer)\n\($0.path)", places: [$0]) }
                let named = Dictionary(grouping: list, by: \.name)
                LazyVStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("プロジェクト").font(.subheadline.weight(.medium)).lineLimit(1).accessibilityAddTraits(.isHeader)
                        Spacer()
                        if cloud.permissions != nil || library.connections.values.contains(where: \.supportsArchive) {
                            HomeButton(title: "アーカイブ済み", symbol: "archivebox", surrounded: false) {
                                library.path = [.archive]
                            }
                        }
                        if library.connections.values.contains(where: \.supportsAllowAlways) {
                            HomeButton(title: WorkspaceAllowed.title, symbol: "shield", surrounded: false) {
                                library.path = [.allowed]
                            }
                        }
                        if library.connections.values.contains(where: \.supportsUsage) {
                            HomeButton(title: WorkspaceUsage.title, symbol: "chart.bar", surrounded: false) {
                                library.path = [.usage]
                            }
                        }
                    }
                    .foregroundStyle(.secondary).frame(minHeight: ChatLayout.target).padding(.top, 12)
                    ForEach(list) { project in
                        projectGroup(project, note: note(project, among: named[project.name] ?? []))
                    }
                    if !temporary.isEmpty {
                        temporaryHeader(temporary.count)
                        if showsTemporary { ForEach(temporary) { projectGroup($0, note: nil) } }
                    }
                    if places.isEmpty && !cloud.loading && !macs.contains(where: { library.connections[$0.id]?.sessions == nil }) {
                        PiRemoteEmpty(symbol: "folder", title: "まだセッションがありません",
                                      text: "「作業を依頼する」から、コンピュータとプロジェクトを選んでください。")
                    }
                    if includesCloud && cloud.cursor != nil {
                        Button("さらに読み込む") { Task { await cloud.refresh(more: true) } }
                            .disabled(cloud.loading).frame(minHeight: ChatLayout.target)
                    }
                    problems
                }
                .homeColumn().padding(.bottom, 18)
            }
            .refreshable { await refresh() }
            .id(workspace.filter)
            .safeAreaBar(edge: .bottom, spacing: 0) { requestBar }
        }
    }
    #endif

    private func refresh() async {
        await library.refresh()
        for connection in library.connections.values where connection.online { await connection.refreshSessions() }
        await cloud.refresh()
    }

    /// On a phone an open session covers this list and follows its own progress.
    private var polls: Bool {
        #if os(macOS)
        // Beside this list, an open session that still works refreshes all of them.
        if case .cloud(let id) = library.path.last, cloud.session(containing: id)?.latest.active == true { return false }
        return phase == .active && includesCloud && cloud.sessions.contains { $0.latest.active }
        #else
        switch library.path.last {
        case nil, .mac: phase == .active && includesCloud && cloud.sessions.contains { $0.latest.active }
        default: false
        }
        #endif
    }

    private var openCloud: String? {
        if case .cloud(let id)? = library.path.last { cloud.session(containing: id)?.id } else { nil }
    }

    private func manage() { library.path = [.computers] }

    #if os(iOS)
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
                HomeButton(title: "コンピュータを追加", symbol: "plus", surrounded: false) { workspace.pairing = true }
            }
        }
        .homeColumn(inset: ChatLayout.column - 4)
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
            .padding(.horizontal, compactFilters ? 8 : 13).frame(minHeight: ChatLayout.target)
            .background(selected ? HomeStyle.fill : .clear, in: Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
    #endif

    /// Tells projects with the same name apart, without a path.
    private func note(_ project: WorkProject, among same: [WorkProject]) -> String? {
        guard same.count > 1 else { return nil }
        if let owner = project.owner { return owner }
        let place = project.places[0]
        guard same.count(where: { $0.computers.contains(place.computer) }) > 1 else { return place.label }
        let parent = ((place.path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        return PiRemoteText.line(parent)
    }

    #if os(iOS)
    /// Stays inside its column, so that large text does not run into the name.
    private var folderIcon: some View {
        Image(systemName: "folder").font(.body).dynamicTypeSize(...DynamicTypeSize.xLarge).frame(width: 24)
    }

    private func temporaryHeader(_ count: Int) -> some View {
        Button { withAnimation(.snappy) { showsTemporary.toggle() } } label: {
            HStack(spacing: 12) {
                folderIcon
                Text("一時フォルダ").font(.callout)
                Text("\(count)").font(.footnote).monospacedDigit()
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    .rotationEffect(.degrees(showsTemporary ? 90 : 0)).frame(width: ChatLayout.target)
            }
            .foregroundStyle(.secondary).frame(minHeight: ChatLayout.target).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("一時フォルダ、\(count)件")
        .accessibilityValue(showsTemporary ? "表示中" : "非表示")
    }

    private func projectGroup(_ project: WorkProject, note: String?) -> some View {
        let all = expanded.contains(project.id)
        // A session that is working is never behind "もっと見る".
        let rows = project.rows.enumerated().filter { all || $0.offset < Self.few || $0.element.active }.map(\.element)
        let hidden = project.rows.count - rows.count
        let several = project.computers.count > 1
        let open = !closed.contains(project.id)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button { withAnimation(.snappy) { toggle(project) } } label: {
                    HStack(spacing: 12) {
                        folderIcon
                        HStack(spacing: 8) {
                            Text(project.name).font(.headline).lineLimit(1).layoutPriority(1)
                            if let note { Text(note).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
                            Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                                .rotationEffect(.degrees(open ? 90 : 0))
                            if !open, let mark = foldedMark(project) { icon(mark).font(.footnote) }
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: ChatLayout.target).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel([project.name, note].compactMap { $0 }.joined(separator: "、"))
                .accessibilityValue(([open ? "表示中" : "非表示"] + (open ? [] : [foldedMark(project)?.label].compactMap { $0 }))
                    .joined(separator: "、"))
                .accessibilityHint(project.location)
                .accessibilityAddTraits(.isHeader)
                if let place = project.start {
                    HomeButton(title: "\(project.name) で新しいセッション", symbol: "square.and.pencil", surrounded: false) {
                        workspace.prepare(library, computer: place.computer, folder: place.path, branch: place.branch)
                    }.foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: ChatLayout.target)
            ForEach(open ? rows : []) { row in
                switch row.session {
                case .local(let session, let id):
                    sessionRow(session.title.isEmpty ? "名前のないセッション" : PiRemoteText.line(session.title),
                               session.state == .waiting ? .waiting : session.state == .running ? .running("実行中")
                                   : session.bot != nil ? .bot : nil,
                               bot: session.bot != nil && session.state != .idle, worktree: row.worktree, agent: row.agent,
                               place: several ? row.label : nil) {
                        workspace.open(session, host: id, in: library)
                    }
                    .contextMenu {
                        if let connection = library.connections[id] {
                            MacSessionMenu(session: session, connection: connection, archived: false, removal: removal)
                        }
                    }
                case .cloud(let session):
                    sessionRow(session.title, session.latest.active ? .running(session.latest.state)
                               : session.latest.status == "failed" ? .failed : nil, agent: row.agent,
                               place: several ? row.label : nil) {
                        library.path = [.cloud(session.latest.id)]
                    }
                    .contextMenu { CloudSessionMenu(session: session, cloud: cloud, removal: removal) }
                }
            }
            if open && (hidden > 0 || (all && project.rows.count > Self.few)) {
                Button {
                    withAnimation(.snappy) {
                        if all { expanded.remove(project.id) } else { expanded.insert(project.id) }
                    }
                } label: {
                    Text(all ? "少なく表示" : "もっと見る").font(.subheadline).foregroundStyle(.secondary)
                        .padding(.leading, 36).frame(maxWidth: .infinity, minHeight: ChatLayout.target, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(all ? "\(project.name) を少なく表示" : "\(project.name) をもっと見る、残り\(hidden)件")
            }
        }
    }

    #endif

    private func toggle(_ project: WorkProject) {
        if closed.remove(project.id) == nil { closed.insert(project.id) }
        Preferences.closedProjects = closed
    }

    /// What goes on in a folded project, with a question to the owner first.
    private func foldedMark(_ project: WorkProject) -> Mark? {
        let waits = project.rows.contains {
            if case .local(let session, _) = $0.session { session.state == .waiting } else { false }
        }
        return waits ? .waiting : project.rows.contains(where: \.active) ? .running("実行中") : nil
    }

    @ViewBuilder private func icon(_ mark: Mark) -> some View {
        switch mark {
        case .running: ProgressView().controlSize(.small)
        case .waiting: ColoredMark(symbol: "hand.raised.fill", color: .orange)
        case .failed: ColoredMark(symbol: "exclamationmark.circle", color: .red)
        case .bot: Image(systemName: "bubble.left.and.text.bubble.right").foregroundStyle(.secondary)
        }
    }

    private enum Mark {
        case running(String), waiting, failed, bot

        var label: String {
            switch self {
            case .running(let state): state
            case .waiting: "承認待ち"
            case .failed: "失敗"
            case .bot: "Botの依頼"
            }
        }
    }

    #if os(iOS)
    /// One line for each session. Its state is only a mark at the end of the line, and
    /// its agent a faint one under the folder, where it takes no room from the title.
    private func sessionRow(_ name: String, _ mark: Mark?, bot: Bool = false, worktree: Bool = false, agent: WorkAgent?,
                            place: String? = nil,
                            open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(name).font(.callout).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                            .multilineTextAlignment(.leading)
                        if worktree { WorktreeMark().font(.footnote) }
                    }
                    if typeSize.isAccessibilitySize, let place { placeLabel(place) }
                }
                Spacer(minLength: 0)
                if !typeSize.isAccessibilitySize, let place {
                    placeLabel(place).frame(maxWidth: 92, alignment: .trailing).layoutPriority(1)
                }
                Group { if let mark { icon(mark) } }.font(.footnote).frame(width: ChatLayout.target)
            }
            .padding(.leading, 36)
            .overlay(alignment: .leading) {
                if let agent {
                    Image(agent.icon).resizable().scaledToFit().frame(width: 13, height: 13)
                        .foregroundStyle(.secondary).frame(width: 24)
                }
            }
            .padding(.vertical, typeSize.isAccessibilitySize ? 8 : 0)
            .frame(minHeight: ChatLayout.target)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityValue([mark?.label, bot ? "Botの依頼" : nil, worktree ? "worktree" : nil, agent?.name, place].compactMap { $0 }.joined(separator: "、"))
    }

    #endif

    private func placeLabel(_ place: String) -> some View {
        Text(place).font(.caption).foregroundStyle(.secondary).lineLimit(1)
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

    #if os(iOS)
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
                } else { Color.clear.frame(width: ChatLayout.target, height: ChatLayout.target) }
            }
        }
        .buttonStyle(.plain).padding(.horizontal, 4)
        .homeSurface(26).homeColumn(inset: ChatLayout.column - 2)
        .padding(.vertical, 8)
    }
    #endif
}

#if os(macOS)
/// A project of the sidebar. Its button shows under the pointer, as in Mail.
private struct WorkProjectLabel<Mark: View>: View {
    let name: String
    let note: String?
    let start: (() -> Void)?
    @ViewBuilder let mark: () -> Mark
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 5) {
            Label(name, systemImage: "folder").lineLimit(1).layoutPriority(1)
            if let note { Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            Spacer(minLength: 0)
            mark().imageScale(.small)
            if let start {
                Button(action: start) { Image(systemName: "plus") }
                    .buttonStyle(.borderless).opacity(hovering ? 1 : 0)
                    .help("\(name) で新しいセッション").accessibilityLabel("\(name) で新しいセッション")
            }
        }
        .onHover { hovering = $0 }
    }
}
#endif

/// White on a selected line, where its own color would be lost.
private struct ColoredMark: View {
    let symbol: String
    let color: Color
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        Image(systemName: symbol).foregroundStyle(prominence == .increased ? .white : color)
    }
}
