import Foundation
import Observation

/// One Cloud Coding session can span many jobs. Both Workspace Runtime
/// sessions and legacy jobs appear in the same list.
struct CloudJob: Decodable, Identifiable, Equatable {
    let codingJobId: String
    let status: String
    let promptPreview: String
    let createdAt: String
    let updatedAt: String
    let sessionKey: String?
    let sessionPvcClaim: String?
    let sessionTitle: String?
    let repositoryUrl: String?
    let branch: String?
    let executionBackend: String?
    let errorMessagePreview: String?
    let agent: String?

    var id: String { codingJobId }
    var group: String {
        for key in [sessionKey, sessionPvcClaim] {
            if let key, !key.isEmpty { return key }
        }
        return id
    }
    var active: Bool { status == "queued" || status == "running" }
    var resumable: Bool {
        status == "succeeded" || (status == "cancelled" && executionBackend == "workspace_runtime")
    }
    var state: String {
        switch status {
        case "queued": "開始待ち"
        case "running": "実行中"
        case "succeeded": "完了"
        case "cancelled": "中止"
        case "failed": "失敗"
        default: "状態不明"
        }
    }
}

struct CloudSession: Identifiable {
    let id: String
    let turns: [CloudJob]
    let latest: CloudJob

    var title: String {
        let name = turns.reversed().compactMap(\.sessionTitle).first { !$0.isEmpty }
            ?? turns.first?.promptPreview ?? ""
        return name.isEmpty ? "クラウドのセッション" : PiRemoteText.line(name)
    }

    /// A manual reload may discover a running turn after the lookup task has ended.
    var pollingID: String? { latest.active ? latest.id : nil }

    var repository: String? { turns.compactMap(\.repositoryUrl).first }
    var project: String { repository.flatMap { URL(string: $0)?.lastPathComponent } ?? "クラウド" }
    var branch: String? { turns.compactMap(\.branch).first }

    static func grouped(_ jobs: [CloudJob]) -> [Self] {
        Dictionary(grouping: jobs, by: \.group).compactMap { key, jobs -> Self? in
            let turns = jobs.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
            guard let latest = turns.last else { return nil }
            return Self(id: key, turns: turns, latest: latest)
        }
        .sorted { ($0.latest.updatedAt, $0.id) > ($1.latest.updatedAt, $1.id) }
    }
}

struct CloudTurn {
    let prompt: String
    let response: String
    let failure: String?
    let pullRequest: URL?
    let submissionFailed: Bool

    /// Only the agent answer belongs in the transcript. Never concatenate
    /// arbitrary tool payloads, traces or environment variables.
    init(data: Data, jobID: String) throws {
        typealias Object = [String: Any]
        guard let root = try JSONSerialization.jsonObject(with: data) as? Object,
              let job = root["job"] as? Object, job["coding_job_id"] as? String == jobID,
              let prompt = job["prompt"] as? String else { throw TachyonAPI.APIError.badResponse }
        self.prompt = prompt
        failure = job["error_message"] as? String
        func text(_ item: Any?, depth: Int = 0) -> String? {
            if let string = item as? String { return string }
            guard depth < 8, let dict = item as? Object else { return nil }
            for key in ["text", "delta", "content", "message", "output"] {
                if let string = dict[key] as? String { return string }
            }
            for key in ["params", "item", "body"] {
                if let value = text(dict[key], depth: depth + 1) { return value }
            }
            return nil
        }
        let output = (job["normalized_output"] as? Object)?["body"]
        let events = job["raw_events"] as? [Object] ?? []
        let answer = text(output)
        response = answer.flatMap { $0.isEmpty ? nil : $0 } ?? events.compactMap { event -> String? in
            guard let name = event["event_type"] as? String,
                  name.range(of: #"(?i)^(?:(?:codex|pi|opencode|response|item)[_/.])*(?:agent[_/.]?message(?:[_/.]?text)?|(?:output[_/.])?text)[_/.]?delta$"#,
                             options: .regularExpression) != nil else { return nil }
            return text(event["payload"])
        }.joined()
        let body = output as? Object
        if let link = body?["pr_url"] as? String,
           let match = link.wholeMatch(of: #/(https:\/\/github\.com\/[^/]+\/[^/]+)\/pull\/[1-9][0-9]*/#),
           CloudRepository.valid(String(match.1)) {
            pullRequest = URL(string: link)
        } else { pullRequest = nil }
        submissionFailed = (body?["submission"] as? Object)?["status"] as? String == "failed"
    }
}

struct CloudRepository: Decodable, Identifiable {
    let htmlUrl: String
    let defaultBranch: String
    let isPrivate: Bool
    enum CodingKeys: String, CodingKey { case htmlUrl, defaultBranch, isPrivate = "private" }

    var id: String { htmlUrl }
    var name: String { String(htmlUrl.dropFirst("https://github.com/".count)) }

    static func valid(_ url: String) -> Bool {
        url.wholeMatch(of: #/https:\/\/github\.com\/[A-Za-z0-9_-][A-Za-z0-9_.-]*\/[A-Za-z0-9_.-]+/#) != nil
            && ![".", ".."].contains(String(url.split(separator: "/").last ?? ""))
    }
}

struct CloudCapabilities: Decodable, Equatable {
    let canCreate: Bool
    let canCancel: Bool
    let canSelectRepository: Bool
    let canClonePrivateRepositories: Bool
    var canStart: Bool { canCreate && canSelectRepository }
}

@MainActor
struct WorkspaceCloudAPI {
    typealias Request = (String, String, [String: String], [String: Any]?) async throws -> Data
    private static let jobs = "v1/agent/cloud-coding-jobs"
    private static let repos = "v1/apps/github/repositories"
    let request: Request

    struct Page: Decodable {
        let jobs: [CloudJob]
        let capabilities: CloudCapabilities
        let nextCursor: String?
    }

    func list(cursor: String? = nil, archived: Bool = false) async throws -> Page {
        var query = ["limit": "50", "archived": String(archived)]
        query["cursor"] = cursor
        return try BotAPI.decode(await request("GET", Self.jobs, query, nil))
    }

    struct Repositories: Decodable {
        let repositories: [CloudRepository]
        let hasNextPage: Bool
    }

    func repositories(search: String, page: Int) async throws -> Repositories {
        var query = ["per_page": "50", "page": String(page)]
        if !search.isEmpty { query["search"] = search }
        return try BotAPI.decode(await request("GET", Self.repos, query, nil))
    }

    private func check(_ id: String) throws {
        guard id.wholeMatch(of: #/[0-9A-Za-z_-]+/#) != nil else { throw TachyonAPI.APIError.badResponse }
    }

    func turn(_ id: String) async throws -> CloudTurn {
        try check(id)
        return try CloudTurn(data: await request("GET", "v1/agent/coding-jobs/\(id)", [:], nil), jobID: id)
    }

    func cancel(_ id: String) async throws {
        try check(id)
        _ = try await request("POST", "\(Self.jobs)/\(id)/cancel", [:], nil)
    }

    /// Any job of a session stands for all of its jobs.
    func setArchived(_ on: Bool, _ id: String) async throws {
        try check(id)
        _ = try await request("PATCH", "\(Self.jobs)/\(id)/session", [:], ["archived": on])
    }

    enum Action {
        case start(repository: String, branch: String, agent: String)
        case resume(CloudJob)
    }

    func submit(_ text: String, action: Action, permissions: CloudCapabilities) async throws -> String {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard permissions.canCreate, !prompt.isEmpty else { throw TachyonAPI.APIError.badResponse }
        var body: [String: Any] = ["prompt": prompt]
        switch action {
        case let .start(repository, branch, agent):
            guard permissions.canSelectRepository, CloudRepository.valid(repository),
                  ["pi", "codex"].contains(agent) else { throw TachyonAPI.APIError.badResponse }
            body["repository_url"] = repository
            if !branch.isEmpty { body["branch"] = branch }
            body["agent"] = agent
            // A phone hand-off does not grant permission to publish code.
            body["workspace_options"] = ["git_policy": "local_only", "max_turns": 20, "budget_cents": 1000]
        case let .resume(job):
            try check(job.id)
            guard job.resumable else { throw TachyonAPI.APIError.badResponse }
            body["resume_coding_job_id"] = job.id
        }
        struct Receipt: Decodable { let codingJobId: String }
        let receipt: Receipt = try BotAPI.decode(await request("POST", Self.jobs, [:], body))
        try check(receipt.codingJobId)
        return receipt.codingJobId
    }
}

@Observable @MainActor
final class WorkspaceCloud {
    let api: WorkspaceCloudAPI?
    /// Whether this lists what the person put away, or everything else.
    let archived: Bool
    private(set) var permissions: CloudCapabilities?
    private(set) var sessions: [CloudSession] = []
    private(set) var loading = false
    private(set) var problem: String?
    private(set) var cursor: String?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var pages: [WorkspaceCloudAPI.Page] = []
    var drafts: [String: String] = [:]

    init(api: WorkspaceCloudAPI?, archived: Bool = false) {
        self.api = api
        self.archived = archived
    }

    static func message(_ error: Error) -> String {
        switch error {
        case TachyonAPI.APIError.http(400, _, _), TachyonAPI.APIError.http(422, _, _):
            return "リポジトリ、ブランチ、依頼内容を確認してください。"
        case TachyonAPI.APIError.http(404, _, _):
            return "指定したクラウドの作業またはリポジトリが見つかりません。"
        case TachyonAPI.APIError.http(409, _, _):
            return "クラウドの作業状況が変わりました。更新して確認してください。"
        default:
            return BotLibrary.message(error)
        }
    }

    /// Moves a session between this list and the other one. `moved` runs before the list is read again.
    func move(_ session: CloudSession, moved: @MainActor () -> Void = {}) async throws {
        guard let api, !session.latest.active else { return }
        try await api.setArchived(!archived, session.latest.id)
        sessions.removeAll { $0.id == session.id }
        moved()
        await refresh()
    }

    func session(containing job: String) -> CloudSession? {
        sessions.first { $0.turns.contains { $0.id == job } }
    }

    /// The server paginates by job ID, not update time. Polling keeps all
    /// loaded pages and can reuse an older, settled page at the same cursor.
    func refresh(more: Bool = false, polling: Bool = false) async {
        guard let api, !more || (cursor != nil && !loading), !polling || !loading else { return }
        revision += 1
        let mine = revision
        loading = true
        defer { if mine == revision { loading = false } }
        do {
            var loaded = more ? pages : []
            var seen = Set(loaded.compactMap(\.nextCursor))
            let count = more ? pages.count + 1 : max(pages.count, 1)
            var permissions = self.permissions
            for index in loaded.count..<count {
                let after = loaded.last?.nextCursor
                if index > 0 && after == nil { break }
                let page: WorkspaceCloudAPI.Page
                if polling, index > 0, pages[index - 1].nextCursor == after,
                   !pages[index].jobs.contains(where: \.active) {
                    page = pages[index]
                } else {
                    page = try await api.list(cursor: after, archived: archived)
                    guard mine == revision, !Task.isCancelled else { return }
                    permissions = page.capabilities
                }
                if let token = page.nextCursor, token.isEmpty || !seen.insert(token).inserted {
                    throw TachyonAPI.APIError.badResponse
                }
                loaded.append(page)
            }
            let jobs = Dictionary(loaded.flatMap(\.jobs).map { ($0.id, $0) }, uniquingKeysWith: {
                $0.updatedAt >= $1.updatedAt ? $0 : $1
            })
            pages = loaded
            sessions = CloudSession.grouped(Array(jobs.values))
            self.permissions = permissions
            cursor = loaded.last?.nextCursor
            problem = nil
        } catch {
            guard mine == revision, !Task.isCancelled else { return }
            switch error {
            case TachyonAPI.APIError.http(401, _, _), TachyonAPI.APIError.http(403, _, _),
                 TachyonAPI.APIError.http(404, _, _):
                revoke()
            default:
                permissions = nil
                problem = Self.message(error)
            }
        }
    }

    func revoke() {
        revision += 1
        loading = false
        pages = []
        sessions = []
        cursor = nil
        permissions = nil
        drafts = [:]
        problem = "このアカウントではクラウドを利用できません。"
    }
}
