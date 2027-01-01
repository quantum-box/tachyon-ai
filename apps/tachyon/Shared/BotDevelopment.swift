import Foundation
import Observation

/// Development the reader asked a Bot for in this chat. The agent pushes and
/// opens the pull request itself; the app only shows how the work goes.
struct BotDevelopment: Identifiable, Decodable, Equatable {
    struct Run: Decodable, Equatable {
        let status: String
        let codingJobId: String?
    }

    let id: String
    let title: String
    let repository: String?
    /// The reader's own Mac it runs on, none in a Workspace.
    let mac: String?
    let runs: [Run]

    var place: String {
        [repository?.split(separator: "/").last.map(String.init), mac.map { "\($0) で実行" }]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

struct BotDevelopmentList: Decodable {
    let available: Bool
    let work: [BotDevelopment]
}

/// What a coding job says about itself. Nothing else of the job is kept.
struct BotDevelopmentJob: Decodable, Equatable {
    enum Status: String { case queued, running, succeeded, failed, cancelled, hidden, unknown }

    let status: Status
    let pullRequest: URL?
    /// The work finished, but its changes did not reach GitHub.
    let submissionFailed: Bool

    static let hidden = BotDevelopmentJob(status: .hidden)

    private init(status: Status) {
        self.status = status
        pullRequest = nil
        submissionFailed = false
    }

    private enum Outer: String, CodingKey { case job }
    private enum Job: String, CodingKey { case status, normalizedOutput }
    private enum Output: String, CodingKey { case body }
    private enum Body: String, CodingKey { case prUrl, submission }
    private enum Submission: String, CodingKey { case status }

    init(from decoder: Decoder) throws {
        let job = try decoder.container(keyedBy: Outer.self).nestedContainer(keyedBy: Job.self, forKey: .job)
        status = Status(rawValue: try job.decode(String.self, forKey: .status)) ?? .unknown
        // The result may be any JSON, or nothing yet.
        let body = try? job.nestedContainer(keyedBy: Output.self, forKey: .normalizedOutput)
            .nestedContainer(keyedBy: Body.self, forKey: .body)
        pullRequest = (try? body?.decode(String.self, forKey: .prUrl)).flatMap(Self.pullRequest)
        let submission = try? body?.nestedContainer(keyedBy: Submission.self, forKey: .submission)
        submissionFailed = (try? submission?.decode(String.self, forKey: .status)) == "failed"
    }

    var ended: Bool { ![.queued, .running, .unknown].contains(status) }

    /// Only a pull request on github.com becomes a link.
    static func pullRequest(_ text: String) -> URL? {
        text.wholeMatch(of: #/https://github\.com/[A-Za-z0-9_.\-]+/[A-Za-z0-9_.\-]+/pull/[1-9][0-9]*/#) == nil
            ? nil : URL(string: text)
    }
}

/// The development list of one Bot chat.
@MainActor
@Observable
final class BotDevelopments {
    private let api: BotAPI
    private let botID: String
    private(set) var items: [BotDevelopment] = []
    private(set) var jobs: [String: BotDevelopmentJob] = [:]
    /// This server or company has no such list, so there is nothing to ask again.
    private(set) var unavailable = false
    private var refreshing = false

    init(api: BotAPI, botID: String) {
        self.api = api
        self.botID = botID
    }

    var active: Int { items.filter { isActive($0) }.count }

    func isActive(_ item: BotDevelopment) -> Bool {
        guard let run = item.runs.last else { return false }
        if run.status == "starting" { return true }
        guard run.status == "started", let id = run.codingJobId else { return false }
        return jobs[id]?.ended != true
    }

    func label(_ item: BotDevelopment) -> String {
        guard let run = item.runs.last, run.status != "starting" else { return "開始しています" }
        if run.status == "failed" { return "開始できませんでした" }
        guard run.status == "started", let id = run.codingJobId else { return "開始を確認できません" }
        guard let job = jobs[id] else { return "受付済み" }
        switch job.status {
        case .queued: return "開始待ち"
        case .running: return "実行中"
        case .succeeded: return job.submissionFailed ? "PRを作れませんでした" : "作業完了"
        case .failed: return "失敗"
        case .cancelled: return "中止"
        case .hidden: return "状態を見る権限がありません"
        case .unknown: return "受付済み"
        }
    }

    /// A later run adds to the same pull request, so an earlier one still counts.
    func pullRequest(_ item: BotDevelopment) -> URL? {
        for run in item.runs.reversed() {
            if let id = run.codingJobId, let url = jobs[id]?.pullRequest { return url }
        }
        return nil
    }

    /// A failed look leaves the chat and the last known list as they are.
    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            let list = try await api.developments(botID)
            unavailable = !list.available
            items = list.available ? list.work : []
        } catch {
            if BotLibrary.accessLost(error) {
                unavailable = true
                items = []
            }
            return
        }
        for item in items {
            guard !Task.isCancelled else { return }
            guard let id = item.runs.last?.codingJobId, jobs[id]?.ended != true else { continue }
            do { jobs[id] = try await api.developmentJob(id) }
            catch { if BotLibrary.accessLost(error) { jobs[id] = .hidden } }
        }
    }
}
