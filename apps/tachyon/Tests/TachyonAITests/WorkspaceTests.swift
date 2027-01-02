import XCTest
@testable import TachyonAI

final class WorkspaceTests: XCTestCase {
    func testRepeatFindsOnlyTheChosenQuestionAndItsFiles() throws {
        var conversation = Transcript()
        let file = Attachment(filename: "private.txt", contentType: "text/plain", data: Data("secret".utf8))
        conversation.appendUser("入力欄を直す", files: [file])
        conversation.apply(.text("高さをそろえる", source: .say))
        let first = try XCTUnwrap(conversation.messages.last?.id)
        conversation.apply(.user("別の質問"))
        conversation.apply(.text("別の回答", source: .say))

        XCTAssertEqual(conversation.request(for: first)?.files, [file])
        XCTAssertEqual(conversation.request(for: first)?.text, "入力欄を直す")
        XCTAssertNil(conversation.request(for: conversation.messages[0].id))
        XCTAssertNil(conversation.request(for: UUID()))
    }

    func testWithdrawingProjectFilesKeepsTypedTextAndExplicitAttachments() throws {
        let id = UUID()
        let automatic = Attachment(filename: "同名.txt", contentType: "text/plain", data: Data("project".utf8), projectFileID: id)
        let manual = Attachment(filename: "同名.txt", contentType: "text/plain", data: Data("manual".utf8))
        var drafts = ChatDrafts()
        drafts.current.files = [automatic]
        XCTAssertFalse(drafts.current.hasInput)
        XCTAssertTrue(drafts.visibleUnsent(includeCurrent: true, projectID: "p").isEmpty)
        XCTAssertTrue(ChatDrafts.Draft(files: [manual]).hasInput)
        drafts.switchConversation(from: nil, projectID: "p", to: nil)
        XCTAssertTrue(drafts.unsent.isEmpty)
        drafts.current = .init(text: "続ける", files: [automatic, manual])
        let first = drafts.current.id
        drafts.switchConversation(from: nil, projectID: "p", to: "s1")
        drafts.current = .init(text: "s1追記", files: [automatic])
        drafts.switchConversation(from: "s1", to: "s2")
        drafts.current.files = [automatic, manual]
        drafts.removeProjectFiles([id])
        XCTAssertEqual(drafts.current.files, [manual])
        drafts.switchConversation(from: "s2", to: "s1")
        XCTAssertEqual(drafts.current.text, "s1追記")
        XCTAssertTrue(drafts.current.files.isEmpty)
        drafts.switchConversation(from: "s1", to: nil, resuming: first)
        XCTAssertEqual(drafts.current.id, first)
        XCTAssertEqual(drafts.current.text, "続ける")
        XCTAssertEqual(drafts.current.files, [manual])

        var conversation = Transcript()
        conversation.appendUser("送信済み", files: [automatic])
        let rejected = conversation.beginSend("未送信", files: [automatic, manual])
        conversation.failSend(rejected.id, error: URLError(.notConnectedToInternet), beforeRequest: true)
        conversation.removeProjectFiles([id])
        XCTAssertEqual(conversation.messages.first?.attachments, [automatic.filename])
        XCTAssertTrue(conversation.messages.first?.files.isEmpty == true)
        XCTAssertEqual(conversation.retry(rejected.id)?.files, [manual])
    }

    func testCompactDiffCountsStayExactBelowTenThousand() {
        XCTAssertEqual(WorkspaceDiff.compactCount(0), "0")
        XCTAssertEqual(WorkspaceDiff.compactCount(2_153), "2,153")
        XCTAssertEqual(WorkspaceDiff.compactCount(9_999), "9,999")
        XCTAssertEqual(WorkspaceDiff.compactCount(10_000), "1万")
        XCTAssertEqual(WorkspaceDiff.compactCount(19_190), "1.9万")
        XCTAssertEqual(WorkspaceDiff.compactCount(35_000), "3.5万")
    }

    func testUnifiedPatchPreservesHeadersNumbersAndControlCharacters() throws {
        let raw = """
        diff --git a/old.txt b/old.txt
        --- a/old.txt
        +++ /dev/null
        @@ -17,2 +0,0 @@
        --- comment
        -old
        diff --git a/a b.swift b/a b.swift
        --- a/a b.swift
        +++ b/a b.swift
        @@ -10,2 +10,3 @@ body
         context
        -remove
        +++ value
        +extra\u{202e}
        \\ No newline at end of file
        """
        let diff = WorkspaceDiff(.init(diff: raw, truncated: true))
        XCTAssertTrue(diff.truncated)
        XCTAssertEqual(diff.files.map(\.path), ["old.txt", "a b.swift"])
        XCTAssertEqual(diff.deletions, 3)
        XCTAssertEqual(diff.additions, 2)
        XCTAssertEqual(diff.files[0].numbers[4], 17)
        XCTAssertEqual(diff.files[1].numbers[12], 11)
        XCTAssertEqual(diff.files[1].numbers[13], 12)
        XCTAssertNil(diff.files[1].numbers[14])
        XCTAssertEqual(diff.files.flatMap(\.lines).map(\.text).joined(separator: "\n"), PiRemoteText.visible(raw))
        XCTAssertTrue(diff.files[1].lines.contains { $0.text == "+extra⟨U+202E⟩" })
        XCTAssertTrue(WorkspaceDiff(.init(diff: "", truncated: false)).files.isEmpty)
    }

    func testCloudTurnRendersOnlyAnswerEventsAndValidatedPullRequests() throws {
        func turn(link: String, id: String = "1") throws -> CloudTurn {
            let events: [[String: Any]] = [
                ["event_type": "codex.item.agentMessage.delta", "payload": ["params": ["delta": "回答"]]],
                ["event_type": "codex.item.reasoning.summaryTextDelta", "payload": ["text": "推論"]],
                ["event_type": "tool.text_delta", "payload": ["text": "引数"]],
                ["event_type": "text_delta", "payload": ["text": "本文"]]
            ]
            let job: [String: Any] = [
                "coding_job_id": "1", "prompt": "依頼", "raw_events": events,
                "normalized_output": ["body": ["pr_url": link, "submission": ["status": "failed"]] as [String: Any]]
            ]
            return try CloudTurn(data: JSONSerialization.data(withJSONObject: ["job": job]), jobID: id)
        }
        let valid = "https://github.com/example/repository/pull/4"
        let result = try turn(link: valid)
        XCTAssertEqual(result.response, "回答本文")
        XCTAssertEqual(result.pullRequest?.absoluteString, valid)
        XCTAssertTrue(result.submissionFailed)
        for link in ["http://github.com/a/b/pull/4", "https://github.com.evil.example/a/b/pull/4",
                     "https://github.com/../../pull/2", valid + "?query=1", "file:///tmp/4"] {
            XCTAssertNil(try turn(link: link).pullRequest)
        }
        XCTAssertThrowsError(try turn(link: valid, id: "another-job"))
    }
}

@MainActor
final class WorkspaceCloudTests: XCTestCase {
    private typealias Object = [String: Any]
    private let permissions = CloudCapabilities(canCreate: true, canCancel: true, canSelectRepository: true,
                                                canClonePrivateRepositories: true)

    private func job(_ id: String, session: String, state: String = "succeeded", runtime: Bool = true) -> Object {
        let date = "2026-12-\(id)T09:00:00Z"
        return ["coding_job_id": id, "created_at": date, "updated_at": date, "status": state,
                "prompt_preview": "turn \(id)", "repository_url": "https://github.com/sample/repo",
                runtime ? "session_key" : "session_pvc_claim": session,
                "execution_backend": runtime ? "workspace_runtime" : "kubernetes_job_run"]
    }

    private func page(_ jobs: [Object], next: String? = nil) throws -> Data {
        var object: Object = ["jobs": jobs, "capabilities": [
            "can_create": true, "can_cancel": true, "can_select_repository": true,
            "can_clone_private_repositories": false
        ]]
        object["next_cursor"] = next
        return try JSONSerialization.data(withJSONObject: object)
    }

    func testPaginationAndPollingRetainSelectedOlderSessionAndRejectRevokedAccess() async throws {
        var requests: [String] = []
        var forbidden = false
        let api = WorkspaceCloudAPI { method, path, query, body in
            XCTAssertNil(body)
            XCTAssertEqual(method, "GET")
            XCTAssertEqual(path, "v1/agent/cloud-coding-jobs")
            XCTAssertEqual(query["archived"], "false")
            requests.append(query["cursor"] ?? "first")
            if forbidden { throw TachyonAPI.APIError.http(status: 403, code: nil, message: "") }
            if query["cursor"] == "21" {
                var old = self.job("20", session: "legacy", runtime: false)
                old["updated_at"] = "2026-12-30T18:00:00Z"
                return try self.page([old, self.job("19", session: "space")], next: "19")
            }
            if query["cursor"] == "19" {
                return try self.page([self.job("18", session: "legacy", runtime: false)])
            }
            var newest = self.job("22", session: "space", state: "running")
            newest["session_title"] = "開発作業"
            newest["session_pvc_claim"] = "ignored"
            return try self.page([newest, self.job("21", session: "space")], next: "21")
        }
        let cloud = WorkspaceCloud(api: api)
        await cloud.refresh()
        XCTAssertTrue(cloud.permissions?.canStart == true)
        XCTAssertTrue(cloud.permissions?.canClonePrivateRepositories == false)
        await cloud.refresh(more: true)
        XCTAssertEqual(cloud.cursor, "19")
        await cloud.refresh(polling: true)
        XCTAssertEqual(cloud.cursor, "19")
        XCTAssertEqual(cloud.sessions.count, 2)
        let session = try XCTUnwrap(cloud.session(containing: "19"))
        XCTAssertEqual(session.turns.map(\.id), ["19", "21", "22"])
        XCTAssertEqual(session.title, "開発作業")
        XCTAssertEqual(session.project, "repo")
        XCTAssertTrue(session.latest.active)
        XCTAssertEqual(requests, ["first", "21", "first"])
        await cloud.refresh(more: true)
        XCTAssertEqual(cloud.session(containing: "18")?.latest.id, "20")
        XCTAssertNil(cloud.cursor)
        cloud.drafts[session.id] = "保持しない"
        forbidden = true
        await cloud.refresh()
        XCTAssertNil(cloud.cursor)
        XCTAssertNil(cloud.permissions)
        XCTAssertTrue(cloud.drafts.isEmpty)
        XCTAssertTrue(cloud.sessions.isEmpty)
        XCTAssertNotNil(cloud.problem)
        XCTAssertFalse(cloud.loading)
    }

    func testArchivingMovesACloudSessionBetweenTheLists() async throws {
        var away = false
        var calls: [String] = []
        let api = WorkspaceCloudAPI { method, path, query, body in
            if method == "PATCH" {
                calls.append(path)
                away = try XCTUnwrap((body as? [String: Bool])?["archived"])
                return Data("{}".utf8)
            }
            let listed = self.job("01", session: "a")
            return try self.page((query["archived"] == "true") == away ? [listed, self.job("02", session: "a")] : [])
        }
        let cloud = WorkspaceCloud(api: api), archive = WorkspaceCloud(api: api, archived: true)
        await cloud.refresh()
        await archive.refresh()
        XCTAssertTrue(archive.sessions.isEmpty)
        var left = false
        try await cloud.move(XCTUnwrap(cloud.sessions.first)) { left = away && cloud.sessions.isEmpty }
        XCTAssertTrue(left, "the open conversation closes before the list is read again")
        XCTAssertTrue(away)
        XCTAssertTrue(cloud.sessions.isEmpty)
        await archive.refresh()
        try await archive.move(XCTUnwrap(archive.sessions.first))
        XCTAssertFalse(away)
        XCTAssertTrue(archive.sessions.isEmpty)
        XCTAssertEqual(calls, Array(repeating: "v1/agent/cloud-coding-jobs/02/session", count: 2))
    }

    func testManualRefreshRestartsPollingForLateAndResumedCloudTurns() async throws {
        var jobs: [Object] = []
        let cloud = WorkspaceCloud(api: WorkspaceCloudAPI { _, _, _, _ in try self.page(jobs) })
        await cloud.refresh()
        XCTAssertNil(cloud.session(containing: "01")?.pollingID)
        jobs = [job("01", session: "a", state: "running")]
        await cloud.refresh()
        XCTAssertEqual(cloud.session(containing: "01")?.pollingID, "01")
        jobs = [job("01", session: "a")]
        await cloud.refresh(polling: true)
        XCTAssertNil(cloud.session(containing: "01")?.pollingID)
        jobs.append(job("02", session: "a", state: "queued"))
        await cloud.refresh()
        XCTAssertEqual(cloud.session(containing: "01")?.pollingID, "02")
        cloud.revoke()
        XCTAssertNil(cloud.session(containing: "01")?.pollingID)
    }

    func testReadRepositoryAndSubmitWithExplicitBudgetAndNoPublishing() async throws {
        var calls: [String] = []
        var payload: Object?
        let api = WorkspaceCloudAPI { method, path, query, body in
            calls.append(method + " " + path)
            payload = body
            if path == "v1/apps/github/repositories" {
                XCTAssertEqual(query, ["per_page": "50", "page": "2", "search": "repo"])
                return Data(#"{"repositories":[{"html_url":"https://github.com/sample/repo","private":false,"default_branch":"main"}],"has_next_page":false}"#.utf8)
            }
            return Data(#"{"coding_job_id":"job_42"}"#.utf8)
        }
        let choices = try await api.repositories(search: "repo", page: 2)
        let repo = try XCTUnwrap(choices.repositories.first)
        XCTAssertEqual(repo.name, "sample/repo")
        XCTAssertFalse(repo.isPrivate)
        let id = try await api.submit("  要求\n", action: .start(repository: repo.id, branch: repo.defaultBranch, agent: "pi"),
                                      permissions: permissions)
        XCTAssertEqual(id, "job_42")
        XCTAssertEqual(payload?["prompt"] as? String, "要求")
        XCTAssertEqual(payload?["branch"] as? String, "main")
        XCTAssertEqual(payload?["agent"] as? String, "pi")
        let settings = try XCTUnwrap(payload?["workspace_options"] as? Object)
        XCTAssertEqual(settings["git_policy"] as? String, "local_only")
        XCTAssertEqual(settings["budget_cents"] as? Int, 1000)
        XCTAssertEqual(settings["max_turns"] as? Int, 20)
        try await api.cancel(id)
        XCTAssertEqual(calls, ["GET v1/apps/github/repositories", "POST v1/agent/cloud-coding-jobs",
                               "POST v1/agent/cloud-coding-jobs/job_42/cancel"])
    }

    func testResumingUsesOriginalJobAndDoesNotOverrideItsConfiguration() async throws {
        var requests = 0
        let api = WorkspaceCloudAPI { _, _, _, body in
            requests += 1
            XCTAssertEqual(body as? [String: String], ["prompt": "続ける", "resume_coding_job_id": "22"])
            return Data(#"{"coding_job_id":"23"}"#.utf8)
        }
        for (status, runtime, allowed) in [("cancelled", true, true), ("cancelled", false, false),
                                            ("succeeded", false, true), ("running", true, false), ("failed", true, false)] {
            let data = try JSONSerialization.data(withJSONObject: job("22", session: "work", state: status, runtime: runtime))
            let turn: CloudJob = try BotAPI.decode(data)
            do {
                _ = try await api.submit("続ける", action: .resume(turn), permissions: permissions)
                XCTAssertTrue(allowed)
            } catch { XCTAssertFalse(allowed) }
        }
        XCTAssertEqual(requests, 2)
    }

    func testInvalidIDsAndDisallowedRequestsNeverReachTransport() async {
        let api = WorkspaceCloudAPI { _, _, _, _ in
            XCTFail("Unexpected call")
            return Data()
        }
        for name in ["", "..", "../../another", "a?job=other", "a#fragment"] {
            do { _ = try await api.turn(name); XCTFail("Unexpected success") } catch {}
            do { try await api.cancel(name); XCTFail("Unexpected success") } catch {}
            do { try await api.setArchived(true, name); XCTFail("Unexpected success") } catch {}
        }
        let denied = CloudCapabilities(canCreate: false, canCancel: false, canSelectRepository: false,
                                       canClonePrivateRepositories: false)
        let valid = "https://github.com/sample/repo"
        for (url, agent, text, access) in [(valid, "pi", "hello", denied),
            ("https://github.com.example.net/a/b", "pi", "hello", permissions),
            (valid, "pi", "\n ", permissions), (valid, "other", "hello", permissions)] {
            do {
                _ = try await api.submit(text, action: .start(repository: url, branch: "", agent: agent), permissions: access)
                XCTFail("Unexpected success")
            } catch {}
        }
    }
}

@MainActor
final class WorkspaceStateTests: XCTestCase {
    func testClosingARequestStaysInWorkspaceAndPreservesSeparateDraftsPerProject() {
        let library = PiRemoteLibrary(api: { nil })
        let workspace = WorkspaceState()
        workspace.filter = .mac("studio")
        library.presented = true
        workspace.prepare(library, folder: "/first")
        let first = workspace.request
        first.text = "入力欄を調整"
        workspace.closeRequest(in: library)
        XCTAssertTrue(library.presented)
        XCTAssertEqual(library.path, [])

        workspace.prepare(library, folder: "/second")
        XCTAssertTrue(workspace.request.text.isEmpty)
        workspace.request.text = "接続を確認"
        workspace.closeRequest(in: library)
        workspace.prepare(library, folder: "/first")
        XCTAssertTrue(workspace.request === first)
        XCTAssertEqual(workspace.request.text, "入力欄を調整")
        XCTAssertEqual(workspace.drafts.count, 2)
    }

    func testChangingComputerNeverCarriesOverFolderOrApprovalMode() {
        let draft = WorkRequest(id: .new(nil, nil), text: "作業", computer: .mac("first"), folder: "src")
        draft.branch = "branch"
        draft.mode = .auto
        draft.select(.mac("first"))
        XCTAssertEqual(draft.folder, "src")
        draft.select(.cloud)
        XCTAssertEqual(draft.text, "作業")
        XCTAssertNil(draft.folder)
        XCTAssertEqual(draft.mode, .ai)
        XCTAssertEqual(draft.branch, "")
        draft.folder = "https://github.com/sample/project"
        draft.select(.mac("second"))
        XCTAssertNil(draft.folder)
    }

    func testLateStartDoesNotReplaceANotificationOrAnotherDraft() {
        let library = PiRemoteLibrary(api: { nil })
        let workspace = WorkspaceState()
        library.presented = true
        workspace.filter = .mac("a")
        workspace.prepare(library)
        let first = workspace.request
        XCTAssertEqual(first.computer, .mac("a"))
        first.submitting = true
        workspace.closeRequest(in: library)
        XCTAssertEqual(library.path, [.new])
        library.path = [.mac("b"), .session("other")]
        workspace.finish(first, path: [.mac("a"), .session("started")], in: library)
        XCTAssertEqual(library.path, [.mac("b"), .session("other")])
        XCTAssertTrue(workspace.drafts.isEmpty)

        workspace.prepare(library, computer: .cloud, folder: "https://github.com/sample/repo")
        let cloud = workspace.request
        cloud.text = "クラウドへ"
        workspace.prepare(library, computer: .mac("b"), folder: "src")
        let mac = workspace.request
        workspace.finish(cloud, path: [.cloud("job")], in: library)
        XCTAssertTrue(workspace.request === mac)
        XCTAssertEqual(library.path, [.new])
        workspace.finish(mac, path: [.mac("b"), .session("new")], in: library)
        XCTAssertEqual(library.path, [.mac("b"), .session("new")])
        XCTAssertTrue(workspace.drafts.isEmpty)
    }

    func testTheAgentOfASessionIsReadAndAnUnknownOneIsLeftOut() throws {
        func agent(_ word: String?) throws -> WorkAgent? {
            var row: [String: Any] = ["id": "s", "title": "", "folder": "/a", "folder_name": "a", "updated_at": 0,
                                      "state": "idle", "in_terminal": false]
            row["agent"] = word
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let session = try decoder.decode(PiRemoteSession.self, from: JSONSerialization.data(withJSONObject: row))
            return WorkAgent(session.agent ?? "pi")
        }
        XCTAssertEqual(try agent(nil), .pi)
        XCTAssertEqual(try agent("claude-code"), .claudeCode)
        XCTAssertEqual(try agent("codex"), .codex)
        XCTAssertEqual(try agent("antigravity"), .antigravity)
        XCTAssertNil(try agent("another"))
    }

    func testAWorktreeIsReadAndAnOlderComputerDoesNotSay() throws {
        func session(_ more: [String: Any]) throws -> PiRemoteSession {
            let row: [String: Any] = ["id": "s", "title": "", "folder": "/a/app/.claude/worktrees/calm-1a2b3c", "folder_name": "app",
                                      "updated_at": 0, "state": "idle", "in_terminal": false]
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(PiRemoteSession.self, from: JSONSerialization.data(withJSONObject: row.merging(more) { $1 }))
        }
        XCTAssertEqual(try session(["worktree": true]).worktree, true)
        XCTAssertNil(try session([:]).worktree)
    }

    @MainActor func testAnAgentIsChosenBeforeItsModel() {
        let claude = PiRemoteModel(provider: "claude-code", id: "default", name: "Default")
        let codex = PiRemoteModel(provider: "codex", id: "gpt-6", name: "GPT-6")
        let own = PiRemoteModel(provider: "openai-chatgpt", id: "gpt-6", name: "GPT-6")
        let models = PiRemoteModels(models: [own, claude, codex], current: own)
        XCTAssertEqual(models.of(.pi), [own])
        XCTAssertEqual(models.usual(.pi), own)
        XCTAssertEqual(models.usual(.codex), codex)
        XCTAssertNil(models.usual(.antigravity))
        let agy = PiRemoteModel(provider: "antigravity", id: "gemini", name: "Gemini")
        let more = PiRemoteModels(models: [own, claude, codex, agy], current: own)
        XCTAssertEqual(more.offered(for: .pi), [own, agy])
        XCTAssertEqual(more.offered(for: .codex), [codex])

        let draft = WorkRequest(id: .new(nil, nil), computer: .mac("first"))
        draft.select(.claudeCode)
        draft.model = claude
        draft.select(.codex)
        XCTAssertNil(draft.model)
        draft.choose(agy)
        XCTAssertEqual(draft.agent, .antigravity, "its model brings the agent")
        XCTAssertEqual(draft.model, agy)
        draft.select(.codex)
        draft.select(.cloud)
        XCTAssertEqual(draft.agent, .codex)
        draft.select(.mac("first"))
        draft.select(.antigravity)
        draft.select(.cloud)
        XCTAssertEqual(draft.agent, .pi, "the cloud does not run it")
    }

    func testARepositoryIsOneGroupOnEveryComputer() {
        func place(_ computer: String, _ path: String, _ repository: String?) -> WorkspaceFolder.Place {
            .init(computer: computer, path: path, name: (path as NSString).lastPathComponent, repository: repository)
        }
        let keys = WorkspaceFolder.groups([
            place("mac", "/Users/me/git/app", "acme/app"),
            place("mac", "/Users/me/worktrees/fix-1", "Acme/App"),
            place("server", "/home/user/app", nil),
            place("cloud", "https://github.com/acme/app", WorkspaceFolder.repository("https://github.com/acme/app.git")),
        ])
        XCTAssertEqual(Set(keys).count, 1)

        let apart = WorkspaceFolder.groups([
            place("mac", "/a/app", "acme/app"), place("mac", "/b/app", "me/app"), place("server", "/app", nil),
            place("mac", "/a/notes", ""), place("server", "/a/notes", ""),
        ])
        XCTAssertEqual(Set(apart).count, 5, "other owners, an unclear name and folders without a repository")

        let old = WorkspaceFolder.groups([place("mac", "/a/lib", nil), place("server", "/b/Lib", nil)])
        XCTAssertEqual(Set(old).count, 1, "older computers go by the folder's name")
    }

    func testOnlyFoldersTheSystemClearsAreTemporary() {
        for path in ["/tmp", "/tmp/check", "/private/tmp/check", "/var/folders/ab/T/gpt-6.d",
                     "/private/var/folders/ab/T/tmp.2dnn", "/private/var/tmp/x"] {
            XCTAssertTrue(WorkspaceFolder.temporary(path), path)
        }
        for path in ["", "/Users/me/git/pi-rs", "/Users/me/tmp", "/tmpfiles/x", "/private/etc",
                     "https://github.com/quantum-box/tmp"] {
            XCTAssertFalse(WorkspaceFolder.temporary(path), path)
        }
    }
}
