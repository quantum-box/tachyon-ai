import SwiftUI

/// One conversation with pi on the Mac.
struct PiRemoteSessionScreen: View {
    let library: PiRemoteLibrary
    let connection: PiRemoteConnection
    @FocusState private var focused: Bool
    @State private var sheet: Sheet?
    @Environment(\.dynamicTypeSize) private var typeSize

    private enum Sheet: Identifiable {
        case approval(PiRemoteApproval)
        case models, diff
        case text(String, [PiRemoteLine])

        var id: String {
            switch self {
            case .approval(let approval): "approval " + approval.id
            case .models: "models"
            case .diff: "diff"
            case .text: "text"
            }
        }
    }

    private var session: PiRemoteSession? { connection.transcript?.session }
    private var id: String { connection.openID ?? "" }
    private var running: Bool { session.map { $0.state != .idle } ?? false }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .background { ChatBackdrop() }
            .safeAreaInset(edge: .top, spacing: 0) { place }
            .safeAreaInset(edge: .bottom, spacing: 0) { bottom }
            .navigationTitle(session.map { PiRemoteText.line($0.title, limit: 60) } ?? "会話")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("変更を見る", systemImage: "plus.forwardslash.minus") { sheet = .diff }
                        Button(running ? "モデル（作業が終わると変更できます）" : "モデルを変更", systemImage: "cpu") { sheet = .models }
                            .disabled(running)
                    } label: { Label("この会話のメニュー", systemImage: "ellipsis") }
                        .disabled(session == nil || !connection.online)
                }
            }
            .sheet(item: $sheet) { sheet in
                switch sheet {
                case .approval(let approval):
                    PiRemoteApprovalScreen(connection: connection, verifier: library.verifier, approval: approval)
                case .models: PiRemoteModelPicker(connection: connection)
                case .diff: PiRemoteDiffScreen(connection: connection)
                case .text(let title, let lines): PiRemoteTextScreen(title: title, lines: lines)
                }
            }
    }

    /// Which Mac and which folder the next message is for.
    private var place: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Label(connection.mac.label, systemImage: "laptopcomputer").font(.footnote.weight(.semibold))
                Spacer(minLength: 8)
                if let power = connection.power { PiRemoteBattery(power: power).font(.footnote) }
            }
            if let session {
                Text(PiRemoteText.line(session.folder))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
                    .truncationMode(.middle)
                if session.inTerminal {
                    Label("ターミナルで使用中", systemImage: "terminal").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: ChatLayout.columnWidth, alignment: .leading)
        .padding(.horizontal, ChatLayout.inset + 4)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var content: some View {
        if let error = connection.openError, connection.transcript == nil {
            ScrollView {
                ChatLoadFailure(title: "会話を読み込めませんでした", detail: error, retry: connection.reopen).padding(24)
            }
        } else if let transcript = connection.transcript {
            TranscriptScrollView(sending: connection.sending[id] != nil) {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(transcript.items) { item in
                        PiRemoteItemRow(item: item) { title, lines in sheet = .text(title, lines) }.equatable()
                    }
                    if let text = connection.sending[id] {
                        VStack(alignment: .trailing, spacing: 4) {
                            MessageRow(message: ChatMessage(role: .user, text: text), isStreaming: false, onOption: nil)
                                .opacity(0.6)
                            Text("送信中…").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if transcript.session.state == .running {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("作業中…").font(.callout).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .frame(maxWidth: ChatLayout.columnWidth, alignment: .leading)
                .padding(.horizontal, ChatLayout.inset + 4)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
            }
            .id(transcript.session.id)
        } else if connection.online {
            ProgressView("会話を読み込んでいます…")
        } else {
            Color.clear
        }
    }

    private var bottom: some View {
        VStack(spacing: 6) {
            Group {
                if !connection.online { PiRemoteStatus(connection: connection) }
                if let notice = connection.notice {
                    ComposerNotice(text: notice) { connection.notice = nil }
                }
                if let error = connection.openError, connection.transcript != nil {
                    HStack {
                        Text(error).font(.footnote)
                        Spacer(minLength: 0)
                        Button("再読み込み", action: connection.reopen).buttonStyle(.bordered)
                    }
                }
                if let approval = connection.transcript?.approvals.first { card(approval) }
            }
            .frame(maxWidth: ChatLayout.columnWidth)
            .padding(.horizontal, ChatLayout.inset)
            if session != nil { composer }
        }
        .padding(.top, 6)
    }

    private func card(_ approval: PiRemoteApproval) -> some View {
        let others = (connection.transcript?.approvals.count ?? 1) - 1
        return Button {
            focused = false
            sheet = .approval(approval)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "hand.raised.fill").font(.title3).foregroundStyle(.orange).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("pi が確認を待っています" + (others > 0 ? "（ほか \(others) 件）" : ""))
                        .font(.callout.weight(.semibold))
                    Text(PiRemoteText.line(approval.title)).font(.footnote.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(14)
            .background(.background, in: .rect(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.orange.opacity(0.7), lineWidth: 1.5) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("内容を見て、許可か拒否を選びます")
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("メッセージ", text: Binding(
                get: { connection.drafts[id] ?? "" }, set: { connection.drafts[id] = $0 }
            ), prompt: Text(running ? "作業中の pi に伝える" : "pi に頼む").foregroundColor(.primary.opacity(0.56)), axis: .vertical)
                .lineLimit(1...(typeSize.isAccessibilitySize ? 3 : 6))
                .focused($focused)
                .padding(.horizontal, 6)
                .padding(.top, 4)
            HStack(spacing: 8) {
                if let mode = connection.transcript?.mode { modeMenu(mode) }
                if let model = connection.transcript?.model {
                    Text(model.name ?? model.id).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        .accessibilityLabel("モデル: \(model.name ?? model.id)")
                }
                Spacer(minLength: 0)
                if running {
                    round("stop.fill", "作業を停止", .red, enabled: connection.online && !connection.aborting) {
                        Task { await connection.abort() }
                    }
                }
                round("arrow.up", running ? "作業中の pi に送る" : "送信", ChatLayout.blue, enabled: connection.canSend(id)) {
                    focused = false
                    Task { await connection.send() }
                }
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .modifier(ComposerPanel(focused: focused))
    }

    private func modeMenu(_ mode: PiRemoteMode) -> some View {
        Menu {
            // A picker would turn the second line into a choice of its own.
            ForEach(PiRemoteMode.allCases, id: \.self) { choice in
                Toggle(isOn: Binding(get: { choice == mode }, set: { _ in
                    Task { await connection.select(choice, verifier: library.verifier) }
                })) {
                    Text(choice.title)
                    Text(choice.detail)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: mode == .auto ? "bolt.fill" : "hand.raised.fill")
                Text(mode.title)
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .font(.footnote.weight(.medium))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(minHeight: 32)
            .background(.primary.opacity(0.08), in: Capsule())
            .frame(minHeight: ChatLayout.target)
            .contentShape(Rectangle())
        }
        .tint(.primary)
        .disabled(!connection.online)
        .accessibilityLabel("モード: \(mode.title)")
    }

    private func round(_ symbol: String, _ title: String, _ color: Color, enabled: Bool,
                       action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(enabled ? Color.white : .primary.opacity(0.68))
                .frame(width: ChatLayout.target, height: ChatLayout.target)
                .background(enabled ? color : Color.primary.opacity(0.1), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(title)
    }
}

// MARK: - Items

private struct PiRemoteItemRow: View, Equatable {
    let item: PiRemoteItem
    let showAll: (String, [PiRemoteLine]) -> Void

    static func == (a: Self, b: Self) -> Bool { a.item == b.item }

    var body: some View {
        switch item.content {
        case .user(let text):
            MessageRow(message: ChatMessage(role: .user, text: text), isStreaming: false, onOption: nil)
        case .assistant(let text, let done):
            if !text.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    MarkdownView(text).equatable().lineSpacing(4)
                    if done {
                        CopyTextButton(text: text).font(.callout).foregroundStyle(.secondary).buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .tool(let tool): PiRemoteToolRow(tool: tool, showAll: showAll)
        case .notice(let text, let error):
            Label {
                Text(text).textSelection(.enabled)
            } icon: {
                Image(systemName: error ? "exclamationmark.triangle.fill" : "info.circle")
                    .foregroundStyle(error ? .orange : .secondary)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        case .unknown: EmptyView()
        }
    }
}

private struct PiRemoteToolRow: View {
    let tool: PiRemoteItem.Tool
    let showAll: (String, [PiRemoteLine]) -> Void
    @State private var open = false

    private static let preview = 24

    private var status: (symbol: String, color: Color, text: String) {
        switch tool.status {
        case .running: ("circle.dotted", .accentColor, "実行中")
        case .done: ("checkmark.circle", .green, "完了")
        case .failed: ("xmark.circle", .red, "失敗")
        case .denied: ("hand.raised", .orange, "拒否")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { open.toggle() } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    // The checkmark symbol would make the row read as selected.
                    Image(systemName: status.symbol).foregroundStyle(status.color).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(PiRemoteText.line(tool.title.isEmpty ? tool.name : tool.title))
                            .font(.footnote.monospaced())
                            .lineLimit(open ? nil : 2)
                        Text("\(PiRemoteText.line(tool.name, limit: 40)) ・ \(status.text)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .multilineTextAlignment(.leading)
                .padding(12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityValue(open ? "開いています" : "閉じています")
            if open {
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    if let diff = tool.diff { part("変更", PiRemoteLine.diff(diff)) }
                    if !tool.output.isEmpty { part("出力", PiRemoteLine.plain(tool.output)) }
                    if tool.diff == nil && tool.output.isEmpty {
                        Text(tool.status == .running ? "まだ出力はありません" : "出力はありません")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(12)
            }
        }
        .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 12))
    }

    private func part(_ title: String, _ lines: [PiRemoteLine]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            PiRemoteLines(lines: Array(lines.prefix(Self.preview)), lineLimit: 6)
            Button("\(title)をすべて見る（\(lines.count) 行）") { showAll(PiRemoteText.line(tool.title, limit: 60), lines) }
                .font(.footnote.weight(.medium))
                .frame(minHeight: 32)
        }
    }
}

/// Lines wrap instead of scrolling sideways, so nothing is out of sight.
struct PiRemoteLines: View {
    let lines: [PiRemoteLine]
    var lineLimit: Int?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(lines) { line in
                Text(line.text.isEmpty ? " " : line.text)
                    .font(.footnote.monospaced().weight(line.kind == .header ? .semibold : .regular))
                    .foregroundStyle(line.kind == .hunk ? .secondary : .primary)
                    .lineLimit(lineLimit)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background { Rectangle().fill(color(line.kind)) }
            }
        }
    }

    private func color(_ kind: PiRemoteLine.Kind) -> Color {
        switch kind {
        case .added: .green.opacity(0.18)
        case .removed: .red.opacity(0.18)
        default: .clear
        }
    }
}

private struct PiRemoteTextScreen: View {
    let title: String
    let lines: [PiRemoteLine]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView { PiRemoteLines(lines: lines).padding(12) }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完了") { dismiss() } } }
        }
        .piRemotePrivate()
    }
}

// MARK: - Changes and models

private struct PiRemoteDiffScreen: View {
    let connection: PiRemoteConnection
    @State private var lines: [PiRemoteLine]?
    @State private var truncated = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let folder = connection.transcript?.session.folder {
                        Text(PiRemoteText.line(folder)).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    if let error { ChatLoadFailure(title: "変更を読み込めませんでした", detail: error) { Task { await load() } } }
                    else if let lines {
                        if truncated { Label("長いため、一部だけを表示しています。", systemImage: "scissors").font(.footnote) }
                        if lines.isEmpty { PiRemoteEmpty(symbol: "checkmark.circle", title: "変更はありません", text: "このフォルダに、まだ確定していない変更はありません。") }
                        else { PiRemoteLines(lines: lines) }
                    } else { ProgressView("変更を読み込んでいます…").frame(maxWidth: .infinity).padding(.top, 40) }
                }
                .padding(12)
            }
            .navigationTitle("変更")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完了") { dismiss() } } }
        }
        .piRemotePrivate()
        .task { await load() }
    }

    private func load() async {
        error = nil
        do {
            let result = try await connection.diff()
            truncated = result.truncated
            lines = result.diff.isEmpty ? [] : PiRemoteLine.diff(result.diff)
        } catch { self.error = PiRemoteFailure.text(error) }
    }
}

private struct PiRemoteModelPicker: View {
    let connection: PiRemoteConnection
    @State private var models: PiRemoteModels?
    @State private var busy = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let error { Label(error, systemImage: "exclamationmark.triangle") }
                if let models {
                    let current = connection.transcript?.model ?? models.current
                    ForEach(Dictionary(grouping: models.models, by: \.provider).sorted { $0.key < $1.key }, id: \.key) { provider, items in
                        Section(provider) {
                            ForEach(items, id: \.self) { model in
                                Button { select(model) } label: {
                                    HStack {
                                        Text(model.name ?? model.id).foregroundStyle(Color.primary)
                                        Spacer(minLength: 0)
                                        if model.same(as: current) { Image(systemName: "checkmark").foregroundStyle(.tint) }
                                    }
                                }
                                .accessibilityAddTraits(model.same(as: current) ? .isSelected : [])
                            }
                        }
                    }
                } else if error == nil { ProgressView("モデルを読み込んでいます…") }
            }
            .disabled(busy)
            .navigationTitle("モデル")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完了") { dismiss() } } }
        }
        .piRemotePrivate()
        .task {
            do { models = try await connection.models() } catch { self.error = PiRemoteFailure.text(error) }
        }
    }

    private func select(_ model: PiRemoteModel) {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await connection.select(model)
                dismiss()
            } catch { self.error = PiRemoteFailure.text(error) }
        }
    }
}

// MARK: - Approval

/// Shows everything the Mac is about to do before it can be allowed.
struct PiRemoteApprovalScreen: View {
    let connection: PiRemoteConnection
    let verifier: PiRemoteVerifier
    let approval: PiRemoteApproval
    @State private var content: (detail: [PiRemoteLine], diff: [PiRemoteLine])?
    @State private var seenAll = false
    @Environment(\.dismiss) private var dismiss

    private var outcome: PiRemoteOutcome? { connection.transcript?.outcomes[approval.id] }
    /// The Mac replaced it, or took it back while this phone was away.
    private var current: Bool { connection.transcript?.approvals.contains(approval) == true }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        summary
                        if let content {
                            section("実行する内容", content.detail)
                            if !content.diff.isEmpty { section("ファイルの変更", content.diff) }
                            if !approval.complete {
                                Label("長すぎて全部を表示できないため、ここでは許可できません。Mac のターミナルで確かめてください。",
                                      systemImage: "exclamationmark.triangle.fill").font(.callout)
                            }
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if content != nil {
                            Color.clear.frame(height: 1)
                                .onScrollVisibilityChange(threshold: 0.5) { if $0 { seenAll = true } }
                        }
                    }
                    .padding(16)
                }
                Divider()
                TimelineView(.periodic(from: .now, by: 1)) { time in answers(time.date) }
            }
            .navigationTitle("操作の確認")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } } }
        }
        .piRemotePrivate()
        .task {
            content = (PiRemoteLine.plain(approval.detail), approval.diff.map(PiRemoteLine.diff) ?? [])
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            field("道具", PiRemoteText.line(approval.tool))
            field("Mac", connection.mac.label)
            field("フォルダ", PiRemoteText.visible(approval.folder))
        }
    }

    private func field(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.monospaced()).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    private func section(_ title: String, _ lines: [PiRemoteLine]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            PiRemoteLines(lines: lines)
                .padding(.vertical, 8)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
        }
    }

    private func answers(_ now: Date) -> some View {
        let rules = connection.rules(for: approval, seenAll: seenAll, at: now)
        let expired = approval.expires <= now
        return VStack(spacing: 10) {
            if let outcome {
                Text(outcome.title).font(.callout.weight(.medium)).padding(.vertical, 8)
                Button { dismiss() } label: { Text("閉じる").frame(maxWidth: .infinity, minHeight: 30) }
                    .buttonStyle(.bordered)
            } else if !current {
                Text("この確認は終わっているか、内容が変わりました。").font(.callout.weight(.medium)).padding(.vertical, 8)
                Button { dismiss() } label: { Text("閉じる").frame(maxWidth: .infinity, minHeight: 30) }
                    .buttonStyle(.bordered)
            } else {
                if let hint = hint(expired: expired) {
                    Text(hint).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                button("許可", .allowOnce, rules.allowOnce, rules).buttonStyle(.borderedProminent).tint(ChatLayout.blue)
                button("このセッションでは許可", .allowSession, rules.allowSession, rules).buttonStyle(.bordered)
                button("拒否", .deny, rules.deny, rules).buttonStyle(.bordered).tint(.red)
            }
        }
        .frame(maxWidth: 480)
        .padding(16)
        .frame(maxWidth: .infinity)
    }

    private func hint(expired: Bool) -> String? {
        if let notice = connection.notice { return notice }
        if !connection.online { return "Mac とつながるのを待っています。" }
        if connection.answering != nil { return "Mac に送っています…" }
        if expired { return "確認の期限が切れました。" }
        if approval.complete && !seenAll { return "最後まで見ると許可できます。" }
        return nil
    }

    @ViewBuilder
    private func button(_ title: String, _ decision: PiRemoteDecision, _ state: PiRemoteApprovalRules.Button,
                        _ rules: PiRemoteApprovalRules) -> some View {
        if state != .absent {
            Button {
                Task { await connection.answer(approval, decision, seenAll: seenAll, verifier: verifier) }
            } label: {
                Text(title).fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 30)
            }
            .disabled(state != .enabled)
        }
    }
}
