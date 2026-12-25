import SwiftUI

/// Operates pi on the person's own Macs. Separate from the chats with Tachyon.
struct PiRemoteScreen: View {
    @Bindable var library: PiRemoteLibrary
    @Environment(\.scenePhase) private var phase

    var body: some View {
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
        .piRemotePrivate()
        .onChange(of: library.path, initial: true) { library.follow() }
        .onDisappear { library.follow() }
        .onChange(of: phase) {
            switch phase {
            case .background: library.enteredBackground()
            case .active: library.enteredForeground()
            default: break
            }
        }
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

    var body: some View {
        List {
            if let error = failure ?? library.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
            if library.macs.isEmpty {
                PiRemoteEmpty(symbol: "laptopcomputer.and.iphone", title: "まだ Mac がありません",
                              text: "Mac で動いている pi に、この iPhone から指示を出せます。Mac のターミナルで pi remote pair を実行し、表示された QR コードを読み取ってください。")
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
            bar("Mac はオフラインです", detail: "Mac の電源が入っていて、pi のリモート操作が動いているか確かめてください。つながるまで待ちます。",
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
            if let error = connection.sessionsError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
            if let sessions = connection.sessions {
                if sessions.isEmpty {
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
                    .disabled(!connection.online)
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

private struct PiRemoteNewSession: View {
    let connection: PiRemoteConnection
    let open: (String) -> Void
    @State private var folder: PiRemoteFolder?
    @State private var text = ""
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                if !connection.online { PiRemoteStatus(connection: connection) }
                if let error { Label(error, systemImage: "exclamationmark.triangle") }
                Section {
                    if connection.folders.isEmpty {
                        Text("選べるフォルダがありません。").foregroundStyle(.secondary)
                    }
                    ForEach(connection.folders, id: \.self) { item in
                        Button { folder = item } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(PiRemoteText.line(item.name)).foregroundStyle(Color.primary)
                                    Text(PiRemoteText.line(item.path)).font(.caption.monospaced()).foregroundStyle(Color.secondary)
                                }
                                Spacer(minLength: 0)
                                if folder == item { Image(systemName: "checkmark").foregroundStyle(.tint) }
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(folder == item ? .isSelected : [])
                    }
                } header: { Text("\(connection.mac.label) のフォルダ") }
                Section("頼みたいこと") {
                    TextField("例: 落ちているテストを直して", text: $text, axis: .vertical)
                        .lineLimit(3...10)
                        .focused($focused)
                }
            }
            .disabled(busy)
            .navigationTitle("新しい会話")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() } else {
                        Button("始める", action: create).disabled(folder == nil || trimmed.isEmpty || !connection.online)
                    }
                }
            }
        }
        .interactiveDismissDisabled(busy || !trimmed.isEmpty)
        .piRemotePrivate()
        .onAppear { if connection.folders.count == 1 { folder = connection.folders[0] } }
    }

    private func create() {
        guard let folder else { return }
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
