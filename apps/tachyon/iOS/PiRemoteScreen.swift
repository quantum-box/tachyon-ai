import SwiftUI

/// Operates pi on the person's own Macs. Separate from the chats with Tachyon.
struct PiRemoteScreen: View {
    @Bindable var library: PiRemoteLibrary
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if library.unlocked { screens } else { PiRemoteLock(library: library) }
        }
        .piRemotePrivate()
        .onChange(of: library.path, initial: true) { library.follow() }
        .onChange(of: library.connection?.sessions) { library.openWanted() }
        .onDisappear { library.follow() }
        .onChange(of: phase) {
            switch phase {
            case .background: library.enteredBackground()
            case .active: library.enteredForeground()
            default: break
            }
        }
    }

    private var screens: some View {
        NavigationStack(path: $library.path) {
            PiRemoteMacList(library: library)
                .navigationDestination(for: PiRemoteLibrary.Route.self) { route in
                    if let connection = library.connection {
                        switch route {
                        case .mac: PiRemoteSessionList(library: library, connection: connection)
                        case .session: PiRemoteSessionScreen(library: library, connection: connection)
                        }
                    } else {
                        ProgressView()
                    }
                }
        }
    }
}

/// Whoever passes this can run commands on the Macs.
private struct PiRemoteLock: View {
    let library: PiRemoteLibrary

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
                Text("Mac の操作はロックされています").font(.headline)
                Text(library.lockProblem ?? "開いている間は、Mac でコマンドを実行できます。はじめに本人か確かめます。")
                    .font(.callout).foregroundStyle(.secondary)
                Button { Task { await library.unlock() } } label: { Text("ロックを解除").frame(minWidth: 160, minHeight: 30) }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 6)
            }
            .multilineTextAlignment(.center)
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { library.presented = false } }
            }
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
    @Bindable var library: PiRemoteLibrary
    @State private var adding = false
    @State private var removing: PiRemoteMac?
    @State private var busy = false
    @State private var failure: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            if let error = failure ?? library.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
            if library.macs.isEmpty {
                PiRemoteEmpty(symbol: "laptopcomputer.and.iphone", title: "まだ Mac がありません",
                              text: "Mac で動いている pi に、この iPhone から指示を出せます。Mac のターミナルで pi-remote pair を実行し、表示された QR コードを読み取ってください。")
                Button { adding = true } label: { Label("Mac を追加", systemImage: "qrcode.viewfinder") }
                    .disabled(!library.enabled)
            }
            Section {
                ForEach(library.macs) { mac in
                    NavigationLink(value: PiRemoteLibrary.Route.mac(mac.id)) { row(mac) }
                        .swipeActions(allowsFullSwipe: false) { removeButton(mac) }
                        .contextMenu { removeButton(mac) }
                }
            } footer: {
                if library.hosts != nil && !library.enabled {
                    Text("このテナントでは、いま Mac の操作を使えません。登録の削除はできます。")
                }
            }
            if library.canNotify && !library.macs.isEmpty { notices }
        }
        .disabled(busy)
        .navigationTitle("Mac")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("閉じる") { library.presented = false }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { adding = true } label: { Label("Mac を追加", systemImage: "plus") }
                    .disabled(!library.enabled)
            }
        }
        .refreshable { await library.refresh() }
        .task { await library.refresh() }
        .sheet(isPresented: $adding, onDismiss: library.cancelPairing) {
            PiRemotePairingScreen(library: library)
        }
        .confirmationDialog("「\(removing?.label ?? "")」を削除しますか？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { mac in
            Button("削除", role: .destructive) { remove(mac) }
            Button("キャンセル", role: .cancel) {}
        } message: { _ in
            Text("この iPhone から操作できなくなります。もう一度使うには、Mac で QR コードを表示して登録し直してください。Mac の会話やファイルは消えません。")
        }
    }

    private var notices: some View {
        Section {
            Toggle(isOn: Binding(get: { library.wantsNotices }, set: { on in Task { await library.setNotices(on) } })) {
                Label("通知", systemImage: "bell")
            }
            switch library.noticesProblem {
            case .denied:
                Button("iPhone の設定で通知を許可する") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            case .failed:
                Label("通知の登録に失敗しました。通信できる場所で、この画面を下に引いて更新してください。",
                      systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            case nil: EmptyView()
            }
        } footer: {
            Text("この iPhone から頼んだ作業が終わった時と、確認を待っている時に知らせます。通知に出るのは Mac の名前だけで、会話の内容は出ません。")
        }
    }

    private func row(_ mac: PiRemoteMac) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "laptopcomputer").font(.title3).foregroundStyle(.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(mac.label)
                Group {
                    if !library.registered(mac) {
                        Text("登録が解除されています。削除して登録し直してください。")
                    } else if let date = library.host(mac)?.lastConnected {
                        Text("最後の接続: \(date, format: .relative(presentation: .named))")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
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
        case .paused, .connecting: bar("Mac に接続しています…", working: true)
        case .offline:
            bar("Mac はオフラインです", detail: "Mac の電源が入っていて、ターミナルで pi を一度開くとつながります。つながるまで待ちます。",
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

// MARK: - Sessions

private struct PiRemoteSessionList: View {
    @Bindable var library: PiRemoteLibrary
    let connection: PiRemoteConnection
    @State private var creating = false

    var body: some View {
        List {
            if !connection.online {
                PiRemoteStatus(connection: connection)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            if let power = connection.power {
                HStack {
                    Text("Mac の電池")
                    Spacer()
                    PiRemoteBattery(power: power, explains: true)
                }
                .font(.subheadline)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(power.spoken)
            }
            if connection.online && !connection.supportsAIReview {
                PiRemoteUpdateNeeded()
            }
            if let error = connection.sessionsError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
            if let sessions = connection.sessions {
                if sessions.isEmpty && connection.supportsAIReview {
                    PiRemoteEmpty(symbol: "text.bubble", title: "まだ会話がありません",
                                  text: "右上のボタンから、フォルダを選んで始められます。")
                }
                Section {
                    ForEach(sessions) { session in
                        NavigationLink(value: PiRemoteLibrary.Route.session(session.id)) { PiRemoteSessionRow(session: session) }
                    }
                }
            } else if connection.online {
                ProgressView("会話を読み込んでいます…")
            }
        }
        .navigationTitle(connection.mac.label)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { creating = true } label: { Label("新しい会話", systemImage: "square.and.pencil") }
                    .disabled(!connection.online || !connection.supportsAIReview)
            }
        }
        .refreshable { await connection.refreshSessions() }
        .sheet(isPresented: $creating) {
            PiRemoteNewSession(connection: connection) { id in
                creating = false
                library.path = [.mac(connection.mac.id), .session(id)]
            }
        }
    }
}

/// A list gives the icons of its labels a wide column of their own.
private struct PiRemoteTightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
            configuration.title
        }
    }
}

private struct PiRemoteSessionRow: View {
    let session: PiRemoteSession

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(PiRemoteText.line(session.title.isEmpty ? "名前のない会話" : session.title)).lineLimit(2)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { details }
                VStack(alignment: .leading, spacing: 4) { details }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            if session.inTerminal {
                Label("ターミナルで使用中", systemImage: "terminal").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .labelStyle(PiRemoteTightLabel())
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var details: some View {
        switch session.state {
        case .idle: EmptyView()
        case .running: Label("作業中", systemImage: "circle.dotted").foregroundStyle(.tint)
        case .waiting: Label("確認待ち", systemImage: "hand.raised.fill").foregroundStyle(.orange)
        }
        Label(PiRemoteText.line(session.folderName), systemImage: "folder").lineLimit(1)
        Text(session.updated, format: .relative(presentation: .named)).lineLimit(1)
    }
}

private struct PiRemoteUpdateNeeded: View {
    var body: some View {
        Label("AI確認で会話を始めるには、Mac の pi-remote を更新して再接続してください。",
              systemImage: "arrow.down.circle")
            .font(.callout)
            .foregroundStyle(.secondary)
    }
}

/// Asks for the work first. The folder is already chosen: the one used last.
private struct PiRemoteNewSession: View {
    let connection: PiRemoteConnection
    let open: (String) -> Void
    @State private var chosen: PiRemoteFolder?
    @State private var choosing = false
    @State private var text = ""
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var folder: PiRemoteFolder? {
        if let chosen, connection.folders.contains(chosen) { return chosen }
        let last = connection.sessions?.max { $0.updatedAt < $1.updatedAt }?.folder
        return connection.folders.first { $0.path == last } ?? connection.folders.first
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !connection.online {
                        PiRemoteStatus(connection: connection)
                    } else if connection.supportsAIReview {
                        Label("AI確認で開始します。必要な操作だけ承認を求めます。", systemImage: PiRemoteMode.ai.symbol)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        PiRemoteUpdateNeeded()
                    }
                    folderButton
                    TextField("頼みたいこと（例: 落ちているテストを直して）", text: $text, axis: .vertical)
                        .lineLimit(5...)
                        .focused($focused)
                        .padding(14)
                        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 14))
                        .contentShape(Rectangle())
                        .onTapGesture { focused = true }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .disabled(busy)
            .safeAreaInset(edge: .bottom) { bottom }
            .navigationTitle("新しい会話")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() }.disabled(busy) }
            }
        }
        // Pushed, it would leave the button under the keyboard after it returns.
        .sheet(isPresented: $choosing, onDismiss: { focused = true }) {
            PiRemoteFolderPicker(folders: connection.folders, selected: folder) { chosen = $0 }
        }
        .interactiveDismissDisabled(busy || !trimmed.isEmpty)
        .piRemotePrivate()
        .onAppear { focused = true }
    }

    private var folderButton: some View {
        Button {
            focused = false
            choosing = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "folder.fill").foregroundStyle(.tint).accessibilityHidden(true)
                if let folder { PiRemoteFolderLabel(folder: folder) }
                else { Text("選べるフォルダがありません。").foregroundStyle(.secondary) }
                Spacer(minLength: 0)
                if connection.folders.count > 1 {
                    Text("変更").font(.callout).foregroundStyle(.tint)
                    Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary).accessibilityHidden(true)
                }
            }
            .padding(14)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(connection.folders.count < 2)
        .accessibilityHint("作業するフォルダを選びます")
    }

    private var bottom: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(action: create) {
                Group {
                    if busy { HStack(spacing: 8) { ProgressView(); Text("Mac で始めています…") } }
                    else { Text(error == nil ? "始める" : "もう一度始める") }
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(busy || folder == nil || trimmed.isEmpty || !connection.online || !connection.supportsAIReview)
        }
        .padding()
        .background(.bar)
    }

    private func create() {
        guard let folder else { return }
        chosen = folder
        busy = true
        error = nil
        focused = false
        Task {
            defer { busy = false }
            do {
                open(try await connection.create(folder: folder.path, text: trimmed))
            } catch PiRemoteFailure.uncertain {
                error = "会話が始まったか確認できませんでした。いったん閉じて、一覧に増えていないか確かめてください。"
            } catch {
                self.error = PiRemoteFailure.text(error)
            }
        }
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

private struct PiRemoteFolderPicker: View {
    let folders: [PiRemoteFolder]
    let selected: PiRemoteFolder?
    let choose: (PiRemoteFolder) -> Void
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack { list }.piRemotePrivate()
    }

    private var list: some View {
        let found = folders.filter { $0.matches(search) }
        return List {
            section("最近使った順", found.filter { $0.copyOf == nil })
            section("作業コピー（worktree）", found.filter { $0.copyOf != nil })
        }
        .overlay { if found.isEmpty { ContentUnavailableView.search(text: search) } }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "フォルダを探す")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .navigationTitle("フォルダ")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
        }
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
                    .accessibilityAddTraits(folder == selected ? .isSelected : [])
                }
            }
        }
    }
}
