import SwiftUI

struct WorkStatus: View {
    let title: String
    var waiting = false
    var active = true

    var body: some View {
        let color: Color = waiting ? .orange : active ? .blue : .secondary
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(color.opacity(0.11), in: Capsule())
    }
}

struct CloudSessionScreen: View {
    let library: PiRemoteLibrary
    let cloud: WorkspaceCloud
    let jobID: String
    let dictation: Dictation?
    @Environment(\.scenePhase) private var phase
    @State private var busy = false
    @State private var notice: String?
    @State private var confirmingCancel = false
    @State private var confirmingResume = false
    @State private var removal = WorkspaceRemoval()
    @FocusState private var focused: Bool

    private var session: CloudSession? { cloud.session(containing: jobID) }

    var body: some View {
        VStack(spacing: 0) {
            HomeHeader(title: session?.title ?? "セッション",
                       subtitle: session.map { $0.project + " · " + $0.latest.state },
                       openSubtitle: { library.path.append(.computers) }, trailingButtons: 2) {
                HomeBack { library.path = [] }
            } trailing: {
                HomeButton(title: "更新", symbol: "arrow.clockwise") { Task { await cloud.refresh() } }
                SessionMenuButton {
                    if let session {
                        CloudSessionMenu(session: session, cloud: cloud, removal: removal) {
                            if library.path.last == .cloud(jobID) { library.path = [] }
                        }
                    }
                }
                .disabled(session == nil || busy)
            }
            if let session, let api = cloud.api {
                TranscriptScrollView(sending: busy) {
                    LazyVStack(alignment: .leading, spacing: 26) {
                        if let branch = session.branch {
                            Label(PiRemoteText.line(branch), systemImage: "arrow.triangle.branch").font(.footnote.monospaced())
                        }
                        ForEach(session.turns) { CloudTurnRow(job: $0, api: api) }
                    }.homeColumn().padding(.vertical, 16)
                }
                .simultaneousGesture(TapGesture().onEnded { focused = false })
                if let notice = notice ?? cloud.problem {
                    ComposerNotice(text: notice) { self.notice = nil }.homeColumn()
                }
                if session.latest.active && cloud.permissions?.canCancel == true {
                    HomeAction(title: "作業を停止", symbol: "stop.fill", color: HomeStyle.fill,
                               foreground: .red, busy: busy) { confirmingCancel = true }
                        .homeColumn().padding(.vertical, 12)
                        .confirmationDialog("実行中の作業を停止しますか？", isPresented: $confirmingCancel, titleVisibility: .visible) {
                            Button("作業を停止", role: .destructive) { cancel(session.latest) }
                            Button("キャンセル", role: .cancel) {}
                        }
                } else if session.latest.resumable && cloud.permissions?.canCreate == true {
                    composer(session)
                }
            } else if cloud.loading {
                ProgressView("セッションを読み込んでいます…").frame(maxHeight: .infinity)
            } else {
                ChatLoadFailure(title: "セッションを取得できませんでした",
                                detail: cloud.problem ?? "開始直後は一覧への反映に時間がかかります。") {
                    Task { await cloud.refresh() }
                }
                .homeColumn().frame(maxHeight: .infinity)
            }
        }
        .workspaceRemoval(removal)
        .task(id: phase == .active ? jobID : nil) {
            guard phase == .active else { return }
            // Creation returns an id before the list necessarily contains it.
            for retry in 0...3 where session == nil {
                if retry > 0 { do { try await Task.sleep(for: .seconds(2)) } catch { return } }
                guard !Task.isCancelled else { return }
                await cloud.refresh()
                if cloud.problem != nil { return }
            }
        }
        .task(id: phase == .active ? session?.pollingID : nil) {
            guard phase == .active else { return }
            while session?.pollingID != nil {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                guard !Task.isCancelled else { return }
                await cloud.refresh(polling: true)
            }
        }
    }

    private func composer(_ session: CloudSession) -> some View {
        let text = Binding(get: { cloud.drafts[session.id] ?? "" }, set: { cloud.drafts[session.id] = $0 })
        let canSend = !text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let showAction = focused || HomeStyle.controlsStay || canSend || dictation == nil
        return VStack(alignment: .leading, spacing: 0) {
            if let dictation { HomeDictationStatus(dictation: dictation) }
            HomeComposerRows(focused: focused, twoActions: showAction && dictation != nil) {
                TextField("追加の指示を入力", text: text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...(focused || HomeStyle.controlsStay ? 5 : 1)).focused($focused)
                    .sendsOnReturn { if canSend, (dictation?.phase ?? .idle) == .idle { confirmingResume = true } }
            } controls: {
                WorkTextImport(text: text)
                if focused || HomeStyle.controlsStay { Text(session.latest.agent ?? "クラウド").font(.subheadline.weight(.medium)) }
                Spacer(minLength: 0)
                if let dictation { HomeMicrophone(dictation: dictation, text: text) { focused = false } }
                if showAction {
                    PiRemoteRoundButton(symbol: "arrow.up", title: "送信", color: HomeStyle.send,
                                        enabled: canSend && (dictation?.phase ?? .idle) == .idle) { confirmingResume = true }
                }
            }
        }
        .disabled(busy)
        .homeSurface().homeColumn(inset: 20).padding(.vertical, 6)
        .confirmationDialog("このセッションの実行条件を引き継ぎます。追加の指示をクラウドで実行しますか？",
                            isPresented: $confirmingResume, titleVisibility: .visible) {
            Button("続行") { resume(session, text: text.wrappedValue) }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("既存の公開設定によっては GitHub へのプッシュやプルリクエストの作成が行われます。")
        }
    }

    private func cancel(_ job: CloudJob) {
        guard !busy, library.unlocked, library.presented, library.path == [.cloud(jobID)],
              let api = cloud.api, job.active, cloud.permissions?.canCancel == true else { return }
        busy = true
        notice = nil
        Task {
            defer { busy = false }
            do {
                try await api.cancel(job.id)
                await cloud.refresh()
            } catch { notice = WorkspaceCloud.message(error) }
        }
    }

    private func resume(_ session: CloudSession, text: String) {
        guard !busy, library.unlocked, library.presented, library.path == [.cloud(jobID)],
              let api = cloud.api, let permissions = cloud.permissions else { return }
        focused = false
        busy = true
        notice = nil
        Task {
            defer { busy = false }
            do {
                let next = try await api.submit(text, action: .resume(session.latest), permissions: permissions)
                if cloud.drafts[session.id] == text { cloud.drafts[session.id] = nil }
                if library.path == [.cloud(jobID)] { library.path = [.cloud(next)] }
            } catch {
                notice = WorkspaceCloud.message(error) + " 再送する前に、作業が開始されていないか一覧を確認してください。"
            }
        }
    }
}

private struct CloudTurnRow: View {
    let job: CloudJob
    let api: WorkspaceCloudAPI
    @State private var turn: CloudTurn?
    @State private var error: String?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HomeBubble(text: turn?.prompt ?? job.promptPreview)
            if let turn {
                if !turn.response.isEmpty {
                    MarkdownView(turn.response).equatable().lineSpacing(4)
                    CopyTextButton(text: turn.response)
                }
                if let url = turn.pullRequest {
                    Link(destination: url) { Label("GitHub で変更を確認", systemImage: "arrow.up.right.square") }
                } else if turn.submissionFailed {
                    Text("GitHub に変更を反映できませんでした。").foregroundStyle(.red)
                }
            }
            if let failure = turn?.failure ?? job.errorMessagePreview {
                Text(failure).font(.footnote).foregroundStyle(.red).textSelection(.enabled)
            }
            if let error {
                ChatLoadFailure(title: "回答を取得できません", detail: error) { Task { await load() } }
            } else if job.active || turn == nil {
                ProgressView(job.state).font(.footnote)
            } else if turn?.response.isEmpty == true { Text(job.state).foregroundStyle(.secondary) }
        }
        .task(id: "\(job.updatedAt)-\(job.status)-\(phase == .active)") {
            guard phase == .active else { return }
            repeat {
                await load()
                guard job.active else { break }
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
            } while !Task.isCancelled
        }
    }

    private func load() async {
        do {
            let result = try await api.turn(job.id)
            guard !Task.isCancelled else { return }
            turn = result
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            switch error {
            case TachyonAPI.APIError.http(401, _, _), TachyonAPI.APIError.http(403, _, _),
                 TachyonAPI.APIError.http(404, _, _): turn = nil
            default: break
            }
            self.error = WorkspaceCloud.message(error)
        }
    }
}
