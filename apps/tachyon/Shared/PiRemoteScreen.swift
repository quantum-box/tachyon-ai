import SwiftUI
#if os(macOS)
import AppKit
#endif

/// What every form of Workspace does while it is open: it follows the computers, pairs, and leaves with the app.
private struct WorkspaceLife: ViewModifier {
    @Bindable var library: PiRemoteLibrary
    @Bindable var workspace: WorkspaceState
    let dictation: Dictation?
    @Environment(\.scenePhase) private var phase

    private var open: Bool { library.signedIn && library.unlocked }

    func body(content: Content) -> some View {
        content
            .homeCover(isPresented: Binding(get: { workspace.pairing && open }, set: { workspace.pairing = $0 }),
                       onDismiss: library.cancelPairing) {
                PiRemotePairingScreen(library: library)
            }
            .alert("新しい端末を追加しますか？", isPresented: Binding(get: { open && library.joinRequest != nil }, set: { _ in }),
                   presenting: library.joinRequest) { request in
                Button("同じ数字なので許可") { library.answer(request, allow: true) }
                Button("断る", role: .cancel) { library.answer(request, allow: false) }
            } message: { request in
                Text("「\(PiRemoteText.line(request.label))」が「\(library.joinComputer)」を使おうとしています。\n\n\(request.spaced)\n\n新しい端末に同じ数字が出ているときだけ許可してください。許可すると、その端末からこのコンピュータの会話を読み、作業を頼めます。")
            }
            .alert("端末を追加できませんでした", isPresented: Binding(
                get: { open && library.joinProblem != nil }, set: { if !$0 { library.joinProblem = nil } }
            ), presenting: library.joinProblem) { _ in
                Button("閉じる") {}
            } message: { Text($0) }
            .task(id: phase == .active && open) {
                if phase == .active && open { await library.refresh() }
            }
            .task(id: phase == .active && open) {
                if phase == .active && open { await workspace.cloud.refresh() }
            }
            .onChange(of: library.path, initial: true) {
                if case .mac = library.path.first { workspace.pairing = false }
                if workspace.reviewPath != library.path { workspace.reviewPath = nil }
                library.follow()
            }
            .onChange(of: library.connection?.sessions) { library.openWanted() }
            .onDisappear {
                library.follow()
                dictation?.cancel()
            }
            .onChange(of: phase, initial: true) {
                switch phase {
                case .background: library.enteredBackground()
                case .active: library.enteredForeground()
                default: break
                }
            }
    }
}

extension View {
    func workspaceLife(_ library: PiRemoteLibrary, _ workspace: WorkspaceState, _ dictation: Dictation?) -> some View {
        modifier(WorkspaceLife(library: library, workspace: workspace, dictation: dictation))
    }
}

struct WorkspaceSignedOut: View {
    var body: some View {
        ContentUnavailableView("Workspace", systemImage: "lock", description: Text("個人アカウントでログインすると利用できます。"))
    }
}

/// The lock protects the overview, all presentations and incoming notices alike.
struct PiRemoteScreen: View {
    @Bindable var library: PiRemoteLibrary
    @State private var workspace: WorkspaceState
    let dictation: Dictation?

    init(library: PiRemoteLibrary, workspace: WorkspaceState? = nil, dictation: Dictation? = nil) {
        self.library = library
        _workspace = State(initialValue: workspace ?? WorkspaceState())
        self.dictation = dictation
    }

    var body: some View {
        Group {
            if !library.signedIn { WorkspaceSignedOut() }
            else if library.unlocked { screens }
            else { PiRemoteLock(library: library) }
        }
        .foregroundStyle(HomeStyle.ink)
        .background(HomeStyle.paper)
        .piRemotePrivate()
        .workspaceLife(library, workspace, dictation)
    }

    private var covered: Bool {
        switch library.path.last {
        case nil, .mac: false
        default: true
        }
    }

    private func goBack() {
        switch library.path.last {
        case .new: workspace.closeRequest(in: library)
        case .computers: library.path.removeLast()
        default: library.path = []
        }
    }

    private var screens: some View {
        HomeStack(showsTop: covered, canSwipe: !(library.path.last == .new && workspace.request.submitting),
                  back: goBack) {
            // The computers opened from a session lead back to that session.
            if library.path.count > 1, library.path.last == .computers { HomeStyle.paper } else {
                WorkspaceHome(library: library, workspace: workspace, voiceEnabled: dictation != nil)
            }
        } top: { WorkspaceDetail(library: library, workspace: workspace, dictation: dictation) }
    }
}

/// What was opened from the list: a conversation, a new one, or the computers.
struct WorkspaceDetail: View {
    let library: PiRemoteLibrary
    let workspace: WorkspaceState
    let dictation: Dictation?

    var body: some View {
        switch library.path.last {
        case .computers:
            PiRemoteMacList(library: library, workspace: workspace)
        case .new:
            PiRemoteNewSessionScreen(library: library, workspace: workspace, draft: workspace.request, dictation: dictation)
                .id(workspace.request.id)
        case .session(let id):
            if let current = library.connection, case .mac(current.mac.id)? = library.path.first {
                PiRemoteSessionScreen(library: library, connection: current, dictation: dictation,
                                      reviewOnOpen: workspace.reviewPath == library.path)
                    .id([current.mac.id, id])
            } else {
                VStack {
                    HomeButton(title: "Workspace に戻る", symbol: "chevron.left") { library.path = [] }
                    Text("このコンピュータに接続できません。").foregroundStyle(.secondary)
                }
            }
        case .archive:
            WorkspaceArchive(library: library, workspace: workspace)
        case .allowed:
            WorkspaceAllowed(library: library)
        case .cloud(let id):
            CloudSessionScreen(library: library, cloud: workspace.cloud, jobID: id, dictation: dictation)
                .id(id)
        default: EmptyView()
        }
    }
}

/// Whoever passes this can run commands on the Macs.
struct PiRemoteLock: View {
    let library: PiRemoteLibrary

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
                Text("Workspace はロックされています").font(.headline)
                Text(library.lockProblem ?? "コンピュータやクラウドで作業を始めるために、本人確認が必要です。")
                    .font(.callout).foregroundStyle(.secondary)
                HomeAction(title: "ロックを解除", symbol: "lock.open") {
                    Task { await library.unlock() }
                }
                .frame(maxWidth: 240)
                .padding(.top, 6)
            }
            .multilineTextAlignment(.center)
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Workspace")
            .inlineTitle()
            #if os(iOS)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { library.presented = false } }
            }
            #endif
        }
        .task { await library.unlock() }
    }
}

extension View {
    /// The system stores a picture of the last screen when the app leaves. Every
    /// sheet needs this too, because a cover below it does not hide it.
    func piRemotePrivate() -> some View { modifier(PiRemotePrivate()) }
}

private struct PiRemotePrivate: ViewModifier {
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content.overlay {
            if phase == .background {
                ZStack {
                    Rectangle().fill(.background)
                    ChatMark(size: 72)
                }
                .ignoresSafeArea()
            }
        }
    }
}

// MARK: - Macs

private struct PiRemoteMacList: View {
    #if os(macOS)
    private static let top: CGFloat = 20, badge: CGFloat = 32, inset: CGFloat = 14, radius: CGFloat = 12
    #else
    private static let top: CGFloat = 30, badge: CGFloat = 48, inset: CGFloat = 20, radius: CGFloat = 22
    #endif
    @Bindable var library: PiRemoteLibrary
    let workspace: WorkspaceState
    @State private var removing: PiRemoteMac?
    @State private var busy = false
    @State private var failure: String?
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 0) {
            HomeHeader(title: "コンピュータ") {
                HomeButton(title: "戻る", symbol: "chevron.left") { library.path.removeLast() }
            } trailing: {
                HomeButton(title: "コンピュータを追加", symbol: "plus") { workspace.pairing = true }
                    .disabled(!library.enabled)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let error = failure ?? library.error {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    }
                    Text("登録済みのコンピュータ").font(.subheadline.bold()).padding(.top, Self.top)
                    ForEach(library.macs) { mac in
                        row(mac).contextMenu { removeButton(mac) }
                    }
                    if library.enabled {
                        HomeAction(title: "コンピュータを追加", symbol: "plus", color: HomeStyle.fill,
                                   foreground: HomeStyle.ink) { workspace.pairing = true }
                    } else if library.hosts != nil {
                        Text("このテナントでは現在コンピュータの操作を使えません。").foregroundStyle(.secondary)
                    }
                    if library.canNotify && !library.macs.isEmpty { notices }
                    if workspace.cloud.api != nil {
                        Text("クラウド").font(.subheadline.bold()).padding(.top, 24)
                        Button {
                            workspace.filter = .cloud
                            library.path = []
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "cloud").font(.title3).foregroundStyle(.blue)
                                    .frame(width: Self.badge, height: Self.badge).background(.blue.opacity(0.10), in: Circle())
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Workspace").font(.headline)
                                    Text(workspace.cloud.problem ?? "\(workspace.cloud.sessions.count) 件のセッション")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if workspace.cloud.loading { ProgressView() }
                                else { Image(systemName: "chevron.right").foregroundStyle(.tertiary) }
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    Divider()
                    Text("新しいセッションを始めるときに、作業するコンピュータを選べます。")
                        .font(.subheadline).foregroundStyle(.secondary).lineSpacing(5)
                }
                .homeColumn().padding(.bottom, 24)
            }
            .refreshable { await library.refresh(); await workspace.cloud.refresh() }
            // The toolbar of a window has it.
            #if os(iOS)
            HomeAction(title: "新しいセッション", symbol: "square.and.pencil") {
                workspace.prepare(library)
            }
            .homeColumn().padding(.vertical, 12)
            #endif
        }
        .disabled(busy)
        .confirmationDialog("「\(removing?.label ?? "")」を削除しますか？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { mac in
            Button("削除", role: .destructive) { remove(mac) }
            Button("キャンセル", role: .cancel) {}
        } message: { _ in
            Text("この \(ThisDevice.word) から操作できなくなります。もう一度使うには、ほかのつなぎ済みの端末で許可するか、コンピュータで QR コードを表示して登録し直してください。コンピュータの会話やファイルは消えません。")
        }
    }

    private var notices: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { library.wantsNotices }, set: { on in Task { await library.setNotices(on) } })) {
                Label("通知", systemImage: "bell")
            }
            switch library.noticesProblem {
            case .denied:
                Button("\(ThisDevice.word) の設定で通知を許可する") {
                    if let url = ThisDevice.notificationSettings { openURL(url) }
                }
            case .failed:
                Label("通知の登録に失敗しました。通信できる場所で、通知を一度オフにしてからオンにしてください。",
                      systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            case nil: EmptyView()
            }
            Text("作業の終了と確認待ちをコンピュータの名前だけで通知します。会話の内容は表示しません。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func row(_ mac: PiRemoteMac) -> some View {
        let connection = library.connections[mac.id]
        let sessions = connection?.sessions ?? []
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Button {
                    workspace.filter = .mac(mac.id)
                    library.path = []
                } label: {
                    HStack(spacing: 14) {
                        if !typeSize.isAccessibilitySize {
                            Image(systemName: "laptopcomputer").font(.title3)
                                .frame(width: Self.badge, height: Self.badge).background(HomeStyle.paper, in: Circle())
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text(mac.label).font(.headline)
                            if !library.registered(mac) {
                                Text("登録解除済み").foregroundStyle(.secondary)
                            } else if connection?.online == true {
                                Label("接続中", systemImage: "circle.fill").foregroundStyle(.green)
                            } else if let date = library.host(mac)?.lastConnected {
                                Text("最終接続 \(date, format: .relative(presentation: .named))").foregroundStyle(.secondary)
                            }
                            if typeSize.isAccessibilitySize, let power = connection?.power { PiRemoteBattery(power: power) }
                        }.font(.footnote)
                        Spacer(minLength: 0)
                        if !typeSize.isAccessibilitySize, let power = connection?.power { PiRemoteBattery(power: power).font(.caption) }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                Menu { removeButton(mac) } label: { HomeIcon(symbol: "ellipsis", surrounded: false) }
                    .plainMenu()
                    .accessibilityLabel("\(mac.label) の管理")
            }
            if let connection {
                PiRemoteStatus(connection: connection)
                if connection.online {
                    Divider()
                    LabeledContent("作業フォルダ", value: "\(connection.folders.count)件")
                    Button {
                        workspace.filter = .mac(mac.id)
                        library.path = []
                    } label: {
                        LabeledContent("進行中の作業") {
                            Text("実行中 \(sessions.filter { $0.state == .running }.count)件・承認待ち \(sessions.filter { $0.state == .waiting }.count)件")
                        }.frame(minHeight: ChatLayout.target).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
        .font(.subheadline)
        .padding(Self.inset)
        .background(HomeStyle.panel, in: .rect(cornerRadius: Self.radius))
    }

    private func removeButton(_ mac: PiRemoteMac) -> some View {
        Button(role: .destructive) { removing = mac } label: { Label("削除", systemImage: "trash") }
    }

    private func remove(_ mac: PiRemoteMac) {
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                try await library.remove(mac)
            } catch {
                failure = "削除できませんでした。通信できる場所でもう一度お試しください。"
            }
        }
    }
}

struct PiRemoteEmpty: View {
    let symbol: String
    let title: String
    let text: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(title).font(.headline)
            Text(text).font(.callout).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .listRowSeparator(.hidden)
    }
}

/// Why nothing can be done right now. Empty while the Mac is connected.
struct PiRemoteStatus: View {
    let connection: PiRemoteConnection

    var body: some View {
        switch connection.status {
        case .online: EmptyView()
        case .paused, .connecting: bar("コンピュータに接続しています…", working: true)
        case .offline:
            bar("コンピュータはオフラインです", detail: "電源が入っていて、ターミナルで pi を一度開くか pi-remote start を実行するとつながります。つながるまで待ちます。",
                symbol: "wifi.slash")
        case .waiting(let reason): bar(reason, working: true)
        case .stopped(let reason):
            bar(reason, symbol: "exclamationmark.triangle.fill", action: connection.retry)
        }
    }

    private func bar(_ title: String, detail: String? = nil, symbol: String = "", working: Bool = false,
                     action: (() -> Void)? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if working { ProgressView().controlSize(.small) }
            else { Image(systemName: symbol).foregroundStyle(.orange).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.callout.weight(.medium))
                if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                if let action {
                    Button("もう一度つなぐ", action: action).buttonStyle(.bordered)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .contain)
    }
}

struct PiRemoteBattery: View {
    let power: PiRemotePower
    var explains = false

    var body: some View {
        HStack(spacing: 5) {
            if explains, power.plugged || power.low {
                Text(power.plugged ? "電源に接続中" : "残りわずか")
            }
            Text("\(power.percent)%").monospacedDigit()
            Image(systemName: power.symbol)
        }
        .foregroundStyle(power.low ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(power.spoken)
    }
}

struct PiRemoteUpdateNeeded: View {
    var body: some View {
        Label("AI確認で会話を始めるには、コンピュータの pi-remote を更新して再接続してください。",
              systemImage: "arrow.down.circle")
            .font(.callout)
            .foregroundStyle(.secondary)
    }
}

private struct PiRemoteFolderLabel: View {
    let folder: PiRemoteFolder

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(folder.shortPath == "~" ? "ホームフォルダ" : PiRemoteText.line(folder.name)).foregroundStyle(Color.primary).lineLimit(1).truncationMode(.middle)
            Text(PiRemoteText.line(folder.copyOf.map { "\($0) の作業コピー" } ?? folder.shortPath))
                .font(.caption).foregroundStyle(Color.secondary).lineLimit(1).truncationMode(.head)
        }
    }
}

struct PiRemoteFolderPicker: View {
    @Bindable var connection: PiRemoteConnection
    let selected: PiRemoteFolder?
    let choose: (PiRemoteFolder) -> Void
    /// The computer supports adding a folder from the app.
    var canAdd = false
    /// The app runs on this Mac, so it can pick a folder here instead of asking for a path.
    var picksLocalFolder = false
    @State private var search = ""
    @State private var adding = false
    @State private var addError: String?
    @State private var askingPath = false
    @State private var browsing = false
    @State private var path = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack { list }
            .piRemotePrivate()
            .alert("フォルダを追加できません", isPresented: Binding(
                get: { addError != nil }, set: { if !$0 { addError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(addError ?? "")
            }
            .alert("フォルダを追加", isPresented: $askingPath) {
                TextField("/Users/.../folder", text: $path)
                Button("追加") { addFolder(path) }
                Button("キャンセル", role: .cancel) { path = "" }
            } message: {
                Text("このコンピュータのフォルダの絶対パスを入力してください。")
            }
            .sheet(isPresented: $browsing) {
                PiRemoteFolderBrowser(connection: connection) { path in addFolder(path) }
            }
    }

    private var folders: [PiRemoteFolder] { connection.folders }

    private var list: some View {
        let found = folders.filter { $0.matches(search) }
        return List {
            section("最近使った順", found.filter { $0.copyOf == nil })
            section("作業コピー（worktree）", found.filter { $0.copyOf != nil })
        }
        .overlay { if found.isEmpty { ContentUnavailableView.search(text: search) } }
        #if os(iOS)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "フォルダを探す")
        #else
        // The field of a sheet's toolbar pushes the title out of line.
        .safeAreaBar(edge: .top, spacing: 0) {
            HomeSearch(placeholder: "フォルダを探す", query: $search).padding(.horizontal, 16).padding(.vertical, 8)
        }
        #endif
        .literalInput()
        .navigationTitle("フォルダ")
        .inlineTitle()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
            if canAdd {
                ToolbarItem(placement: .primaryAction) {
                    Button("フォルダを追加…") {
                        #if os(macOS)
                        if picksLocalFolder {
                            pickLocalFolder()
                            return
                        }
                        #endif
                        if connection.supportsFolderBrowse {
                            browsing = true
                        } else {
                            askingPath = true
                        }
                    }.disabled(adding)
                }
            }
        }
    }

    #if os(macOS)
    private func pickLocalFolder() {
        guard canAdd, !adding else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "このフォルダを使う"
        panel.message = "エージェントが作業するフォルダを選んでください。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        addFolder(url.path)
    }
    #endif

    private func addFolder(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canAdd, !adding, !trimmed.isEmpty else { return }
        let known = Set(connection.folders.map(\.path))
        adding = true
        Task {
            defer { adding = false }
            do {
                let folders = try await connection.addFolder(trimmed)
                let picked = folders.first { !known.contains($0.path) && Self.sameFolder($0.path, trimmed) }
                    ?? folders.first { Self.sameFolder($0.path, trimmed) }
                    ?? folders.first { !known.contains($0.path) }
                if let picked {
                    self.path = ""
                    choose(picked)
                    dismiss()
                }
            } catch {
                addError = PiRemoteFailure.text(error)
            }
        }
    }

    private static func sameFolder(_ path: String, _ other: String) -> Bool {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
            == URL(fileURLWithPath: other).resolvingSymlinksInPath().standardizedFileURL.path
    }

    @ViewBuilder private func section(_ title: String, _ folders: [PiRemoteFolder]) -> some View {
        if !folders.isEmpty {
            Section(title) {
                ForEach(folders, id: \.self) { folder in
                    Button {
                        choose(folder)
                        dismiss()
                    } label: {
                        HStack(spacing: 10) {
                            PiRemoteFolderLabel(folder: folder)
                            Spacer(minLength: 0)
                            if folder == selected { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                        .contentShape(Rectangle())
                    }
                    .rowButton()
                    .accessibilityAddTraits(folder == selected ? .isSelected : [])
                }
            }
        }
    }
}

struct PiRemoteFolderBrowser: View {
    @Bindable var connection: PiRemoteConnection
    let choose: (String) -> Void
    @State private var requested: String?
    @State private var listing: PiRemoteBrowse?
    @State private var loading = true
    @State private var error: String?
    @State private var tries = 0
    @Environment(\.dismiss) private var dismiss

    private var requestKey: String { "\(requested ?? "")\u{0}\(tries)" }

    var body: some View {
        NavigationStack {
            List {
                if let listing {
                    Section {
                        Button {
                            choose(listing.path)
                            dismiss()
                        } label: {
                            Label("このフォルダを使う", systemImage: "checkmark.circle")
                        }
                        .disabled(listing.path == "/")
                    } footer: {
                        Text(listing.path).lineLimit(2).truncationMode(.middle)
                    }
                    Section("フォルダ") {
                        if listing.folders.isEmpty {
                            Text("この中にフォルダはありません").foregroundStyle(.secondary)
                        } else {
                            ForEach(listing.folders, id: \.self) { folder in
                                Button { requested = folder.path } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: folder.newWorktree == true ? "arrow.triangle.branch" : "folder")
                                            .foregroundStyle(.secondary)
                                        PiRemoteFolderLabel(folder: folder)
                                        Spacer(minLength: 0)
                                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .rowButton()
                            }
                        }
                        if listing.truncated == true {
                            Text("一部のフォルダだけを表示しています").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .overlay {
                if loading && listing == nil {
                    ProgressView()
                } else if let error {
                    VStack(spacing: 12) {
                        Image(systemName: "folder.badge.questionmark").font(.largeTitle).foregroundStyle(.secondary)
                        Text(error).multilineTextAlignment(.center).foregroundStyle(.secondary)
                        Button("もう一度") { tries += 1 }
                    }.padding()
                }
            }
            .literalInput()
            .navigationTitle("フォルダを選ぶ")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    if let home = listing?.home, home != listing?.path {
                        Button("ホーム") { requested = home }
                    }
                    Button {
                        if let parent = listing?.parent { requested = parent }
                    } label: {
                        Image(systemName: "arrow.up")
                    }.disabled(listing?.parent == nil)
                }
            }
            .task(id: requestKey) { await load() }
        }
        .piRemotePrivate()
    }

    private func load() async {
        loading = true
        error = nil
        do {
            let found = try await connection.browseFolders(requested)
            guard !Task.isCancelled else { return }
            listing = found
        } catch {
            guard !Task.isCancelled else { return }
            self.error = PiRemoteFailure.text(error)
        }
        loading = false
    }
}

/// Whether opening Workspace asks for the owner.
struct WorkspaceLockSection: View {
    let library: PiRemoteLibrary

    var body: some View {
        Section {
            Toggle("Workspaceを開く時に確認", isOn: Binding(
                get: { library.asksOwner }, set: { asks in Task { await library.setAsksOwner(asks) } }))
        } footer: {
            Text("オンでは、8時間に1回、\(ThisDevice.proof)で本人か確かめます。オフでは、ロックを解除したこの \(ThisDevice.word) を使う人なら、会話を読んで作業を依頼できます。\n\nオフでも、コンピュータでの操作の許可と、全自動への切り替えでは本人確認をします。")
        }
    }
}
