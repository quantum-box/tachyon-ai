import Foundation
import XCTest
@testable import TachyonAI

/// Real URLSession + SSE, but each request selects its own local response.
/// No credentials, timers, shared mutable handlers or external requests.
private final class SendProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.host?.hasSuffix(".invalid") == true else {
            return fail(.badURL)
        }
        var code = 200
        let body: String
        switch (request.httpMethod, url.path) {
        case ("POST", "/v1/llms/sessions"):
            if url.host == "creation.invalid" { return fail(.timedOut) }
            body = #"{"session_id":"one"}"#
        case ("GET", "/v1/llms/sessions"):
            if url.host == "archive.invalid" {
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(query?.first(where: { $0.name == "limit" })?.value, "50")
                let offset = query?.first(where: { $0.name == "offset" })?.value
                if offset == "0" {
                    let rows = (1...50).map { #"{"id":"\#($0)","name":"項目\#($0)"}"# }
                    body = #"{"sessions":[\#(rows.joined(separator: ","))]}"#
                } else {
                    XCTAssertEqual(offset, "50")
                    body = #"{"sessions":[{"id":"50"},{"id":"one","metadata":{"project_id":"p"}}]}"#
                }
            } else {
                body = #"{"sessions":[{"id":"one","name":"正式なタイトル"}]}"#
            }
        case ("POST", "/v1/llms/sessions/one/agent/execute"):
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
            switch url.host {
            case "rejected.invalid":
                code = 429
                body = #"{"message":"しばらくお待ちください。"}"#
            case "lost.invalid": return fail(.timedOut)
            case "offline.invalid": return fail(.notConnectedToInternet)
            case "partial.invalid":
                body = "data: {\"type\":\"say\",\"text\":\"途中\"}\n\ndata: {\"type\":\"error\",\"message\":\"中断\"}\n\n"
            default:
                body = """
                    data: {"type":"user","text":"質問"}

                    data: {"type":"say","text":"答え"}

                    data: {"type":"done"}


                    """
            }
        case ("GET", "/v1/llms/sessions/one/agent/messages"):
            body = #"{"messages":[{"type":"user","text":"質問"},{"type":"say","text":"答え"}]}"#
        default:
            XCTFail("Unexpected \(url.path)")
            return fail(.badURL)
        }
        let mime = url.path.hasSuffix("/execute") ? "text/event-stream" : "application/json"
        let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": mime])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func fail(_ code: URLError.Code) {
        client?.urlProtocol(self, didFailWithError: URLError(code))
    }
}

@MainActor
private final class SendFixture {
    var scenario = "success"
    var requests = 0
    lazy var api: TachyonAPI = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SendProtocol.self]
        return TachyonAPI(auth: AuthService(), session: URLSession(configuration: config)) { [unowned self] in
            requests += 1
            let url = URL(string: "https://\(scenario).invalid")!
            return Config(apiURL: url, realtimeURL: url, bearerToken: "fixture", operatorID: "fixture",
                          language: "ja", chatModel: "fixture", cleanupModel: "fixture")
        }
    }()
}

@MainActor
final class ChatSendTests: XCTestCase {
    func testGatewayErrorWithoutABodySaysTheServerIsUnreachable() {
        let down = TachyonAPI.APIError.http(status: 503, code: nil, message: "")
        XCTAssertEqual(down.errorDescription, "サーバーに接続できません。しばらくしてからもう一度お試しください。")
        let named = TachyonAPI.APIError.http(status: 503, code: "DATABASE_UNAVAILABLE", message: "データベースが一時的に使えません。")
        XCTAssertEqual(named.errorDescription, "データベースが一時的に使えません。")
    }

    func testArchiveSurvivesRefreshAndRelaunchAndRestoresTheDraftOnlyForItsAccount() async throws {
        let previous = Preferences.lastSessionID
        let first = UUID().uuidString
        let second = UUID().uuidString
        defer {
            Preferences.lastSessionID = previous
            for scope in [first, second] { UserDefaults.standard.removeObject(forKey: "chat.archive.\(scope)") }
        }
        let fixture = SendFixture()
        var scope = first
        let chat = ChatModel(api: fixture.api, archiveScope: { scope })
        chat.draft = "質問"
        chat.send()
        await chat.turn?.value
        chat.draft = "送信前"
        let before = fixture.requests
        chat.setArchived(true, for: "one")
        XCTAssertEqual(fixture.requests, before)
        XCTAssertNil(chat.sessionID)
        XCTAssertTrue(chat.visibleSessions.isEmpty)
        XCTAssertTrue(chat.hasDraft(for: "one"))
        XCTAssertEqual(UserDefaults.standard.stringArray(forKey: "chat.archive.\(first)"), ["one"])
        await chat.refreshSessions()
        XCTAssertEqual(chat.archivedSessions.map(\.id), ["one"])
        chat.open("one")
        XCTAssertEqual(chat.draft, "送信前")
        let reopened = ChatModel(api: fixture.api, archiveScope: { first })
        reopened.restoreLastConversation()
        XCTAssertNil(reopened.sessionID)
        await reopened.refreshSessions()
        XCTAssertEqual(reopened.archivedSessions.map(\.id), ["one"])
        scope = second
        chat.resetForAccountChange()
        await chat.refreshSessions()
        XCTAssertEqual(chat.visibleSessions.map(\.id), ["one"])
        XCTAssertTrue(chat.archivedSessions.isEmpty)
        XCTAssertFalse(chat.hasDraft(for: "one"))
        reopened.setArchived(false, for: "one")
        XCTAssertEqual(reopened.visibleSessions.map(\.id), ["one"])
        XCTAssertTrue(reopened.archivedSessions.isEmpty)
    }

    func testArchiveCanRestoreAnOlderProjectChatAcrossOverlappingPages() async throws {
        let scope = UUID().uuidString
        defer { UserDefaults.standard.removeObject(forKey: "chat.archive.\(scope)") }
        let fixture = SendFixture()
        let chat = ChatModel(api: fixture.api, archiveScope: { scope })
        await chat.refreshSessions()
        chat.setArchived(true, for: "one")
        fixture.scenario = "archive"
        await chat.refreshSessions()
        XCTAssertEqual(chat.nextSessionOffset, 50)
        XCTAssertTrue(chat.archivedSessions.isEmpty)
        await chat.loadOlderSessions()
        XCTAssertNil(chat.nextSessionOffset)
        XCTAssertEqual(chat.visibleSessions.count, 50)
        XCTAssertEqual(chat.archivedSessions.map(\.projectID), ["p"])
        chat.setArchived(false, for: "one")
        XCTAssertEqual(chat.visibleSessions.count, 51)
        XCTAssertEqual(chat.visibleSessions.last?.id, "one")
        await chat.loadOlderSessions()
        XCTAssertEqual(fixture.requests, 3)
    }

    func testSendBeforeSessionCreationAndEchoKeepsExactlyOneLocalRow() async throws {
        let previous = Preferences.lastSessionID
        defer { Preferences.lastSessionID = previous }
        let fixture = SendFixture()
        let chat = ChatModel(api: fixture.api)
        chat.draft = " 質問\n"
        chat.send()
        let row = try XCTUnwrap(chat.messages.first)
        XCTAssertEqual(row.delivery, .sending)
        XCTAssertEqual(row.text, "質問")
        XCTAssertTrue(chat.draft.isEmpty)
        XCTAssertTrue(chat.sending)
        XCTAssertEqual(chat.conversationTitle, "質問")
        XCTAssertNil(chat.sessionID)
        XCTAssertEqual(fixture.requests, 0)
        chat.draft = "次の下書き"
        chat.send()
        chat.send("選択肢")
        XCTAssertFalse(chat.canSend)
        await chat.turn?.value
        XCTAssertEqual(fixture.requests, 3) // create, execute, list
        XCTAssertEqual(chat.messages.map(\.text), ["質問", "答え"])
        XCTAssertEqual(chat.messages.first?.id, row.id)
        XCTAssertNil(chat.messages.first?.delivery)
        XCTAssertEqual(chat.conversationTitle, "正式なタイトル")
        XCTAssertEqual(chat.draft, "次の下書き")
        XCTAssertTrue(chat.canSend)
        var history = Transcript()
        try await fixture.api.history(sessionID: "one").forEach { history.apply($0) }
        XCTAssertEqual(history.messages.map(\.text), ["質問", "答え"])
    }

    func testExplicitRetryReusesFilesAndIDWithoutTouchingNewDraft() async throws {
        let previous = Preferences.lastSessionID
        defer { Preferences.lastSessionID = previous }
        let fixture = SendFixture()
        fixture.scenario = "rejected"
        let chat = ChatModel(api: fixture.api)
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
        try Data("添付の本文".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        chat.attach(urls: [url])
        let file = try XCTUnwrap(chat.attachments.first)
        chat.send()
        let id = try XCTUnwrap(chat.messages.first?.id)
        XCTAssertTrue(chat.attachments.isEmpty)
        XCTAssertEqual(chat.messages.first?.files, [file])
        chat.draft = "消さない"
        await chat.turn?.value
        XCTAssertEqual(chat.messages.count, 1)
        XCTAssertEqual(chat.messages.first?.delivery, .failed("しばらくお待ちください。"))
        XCTAssertFalse(chat.canRestoreRequest)
        chat.restoreRequest()
        chat.retrySend(UUID())
        XCTAssertFalse(chat.isRunning)
        fixture.scenario = "success"
        chat.retrySend(id)
        chat.retrySend(id)
        XCTAssertEqual(chat.messages.map(\.id), [id])
        XCTAssertTrue(chat.sending)
        await chat.turn?.value
        XCTAssertEqual(fixture.requests, 5) // no new session, one retry
        XCTAssertEqual(chat.messages.count, 2)
        XCTAssertEqual(chat.messages.first?.files, [file])
        XCTAssertEqual(chat.messages.first?.id, id)
        XCTAssertNil(chat.messages.first?.delivery)
        XCTAssertEqual(chat.draft, "消さない")
    }

    func testOlderRejectedRowsRemainEditableAndRetryInActualSendOrder() async throws {
        let previous = Preferences.lastSessionID
        defer { Preferences.lastSessionID = previous }
        let fixture = SendFixture()
        fixture.scenario = "rejected"
        let chat = ChatModel(api: fixture.api)
        chat.send("最初")
        await chat.turn?.value
        chat.send("二番目")
        await chat.turn?.value
        let rejected = chat.messages
        XCTAssertEqual(rejected.count, 2)
        fixture.scenario = "success"
        chat.send("質問")
        await chat.turn?.value
        let first = try XCTUnwrap(rejected.first)
        let second = try XCTUnwrap(rejected.last)
        XCTAssertTrue(chat.canRestoreRequest(from: first))
        chat.restoreRequest(from: first.id)
        XCTAssertEqual(chat.draft, "最初")
        XCTAssertFalse(chat.canRestoreRequest(from: second))
        chat.restoreRequest(from: second.id)
        chat.retrySend(first.id)
        XCTAssertFalse(chat.isRunning)
        chat.retrySend(second.id)
        chat.retrySend(second.id)
        XCTAssertEqual(chat.messages.map(\.text), ["質問", "答え", "二番目"])
        await chat.turn?.value
        XCTAssertEqual(chat.messages.map(\.text), ["質問", "答え", "二番目", "答え"])
        XCTAssertEqual(chat.messages[2].id, second.id)
        XCTAssertEqual(chat.draft, "最初")
        XCTAssertEqual(fixture.requests, 9)
    }

    func testSeveralRejectedMessagesSurviveSwitchAlongsideCurrentDraft() async {
        let previous = Preferences.lastSessionID
        defer { Preferences.lastSessionID = previous }
        let fixture = SendFixture()
        fixture.scenario = "rejected"
        let chat = ChatModel(api: fixture.api)
        for text in ["最初", "二番目"] {
            chat.send(text)
            await chat.turn?.value
        }
        chat.draft = "次の下書き"
        chat.startNewChat()
        XCTAssertTrue(chat.hasDraft(for: "one"))
        XCTAssertEqual(chat.unsentChats.map(\.title), ["最初", "二番目"])
        XCTAssertTrue(chat.draft.isEmpty)
        XCTAssertEqual(fixture.requests, 5)
    }

    func testFailureBeforeCreatingSessionCanMoveBackToComposer() async throws {
        let fixture = SendFixture()
        fixture.scenario = "creation"
        let chat = ChatModel(api: fixture.api)
        chat.draft = "元の内容"
        chat.send()
        await chat.turn?.value
        XCTAssertEqual(fixture.requests, 1)
        XCTAssertTrue(chat.messages.last?.delivery?.canRetry == true)
        XCTAssertTrue(chat.canRestoreRequest)
        chat.restoreRequest()
        XCTAssertEqual(chat.draft, "元の内容")
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertTrue(chat.canSend)
    }

    func testUncertainDeliveryCannotBeReplayedAndPartialAnswersStaySeparate() async throws {
        let previous = Preferences.lastSessionID
        defer { Preferences.lastSessionID = previous }
        for scenario in ["lost", "partial", "offline"] {
            let fixture = SendFixture()
            fixture.scenario = scenario
            let chat = ChatModel(api: fixture.api)
            chat.draft = "メモ"
            chat.send("選択肢")
            await chat.turn?.value
            let first = try XCTUnwrap(chat.messages.first)
            XCTAssertEqual(chat.draft, "メモ")
            XCTAssertEqual(first.text, "選択肢")
            if scenario == "partial" {
                XCTAssertNil(first.delivery)
                XCTAssertEqual(chat.messages.last?.text, "途中")
                XCTAssertEqual(chat.messages.last?.failure, "中断")
            } else if scenario == "offline" {
                XCTAssertTrue(first.delivery?.canRetry == true)
            } else {
                guard case .unconfirmed = first.delivery else { return XCTFail("Missing uncertainty") }
            }
            if scenario != "offline" { chat.retrySend(first.id) }
            XCTAssertFalse(chat.isRunning)
            XCTAssertEqual(fixture.requests, scenario == "lost" ? 4 : 3)
        }
    }

    func testTimeoutCanBeConfirmedByFreshHistoryWithoutExecutingAgain() async throws {
        let previous = Preferences.lastSessionID
        defer { Preferences.lastSessionID = previous }
        let fixture = SendFixture()
        fixture.scenario = "lost"
        let chat = ChatModel(api: fixture.api)
        chat.send("質問")
        let id = try XCTUnwrap(chat.messages.first?.id)
        await chat.turn?.value
        XCTAssertEqual(chat.messages.map(\.text), ["質問", "答え"])
        XCTAssertNil(chat.messages.first?.delivery)
        XCTAssertEqual(chat.messages.first?.id, id)
        XCTAssertEqual(fixture.requests, 4) // create, execute, history, list
        XCTAssertFalse(chat.canRestoreRequest)
    }

    func testEarlierIdenticalRequestIsNotAnAcknowledgement() {
        var log = Transcript()
        let old: [AgentEvent] = [.user("質問"), .text("前の回答", source: .say)]
        old.forEach { log.apply($0) }
        let id = log.beginSend("質問", files: []).id
        log.failSend(id, error: URLError(.timedOut), beforeRequest: false)
        log.reconcileSend(id, with: old)
        guard case .unconfirmed = log.messages.last?.delivery else { return XCTFail("Lost pending row") }
        log.reconcileSend(id, with: old + [.user("質問"), .text("回答", source: .say), .user("次の質問")])
        XCTAssertEqual(log.messages.map(\.text), ["質問", "前の回答", "質問", "回答"])
        XCTAssertNil(log.messages[2].delivery)
    }

    func testSwitchingBeforeSessionCreationKeepsBothDrafts() async {
        let previous = Preferences.lastSessionID
        defer { Preferences.lastSessionID = previous }
        let fixture = SendFixture()
        let chat = ChatModel(api: fixture.api)
        chat.draft = "送信前"
        chat.send()
        let turn = chat.turn
        chat.draft = "次の下書き"
        chat.startNewChat()
        await turn?.value
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertTrue(chat.draft.isEmpty)
        XCTAssertEqual(chat.unsentChats.map(\.title), ["次の下書き", "送信前"])
        XCTAssertEqual(fixture.requests, 0)
    }

    func testStopAndAccountChangeBeforeFirstRequestInvalidatePendingWork() async throws {
        let previous = Preferences.lastSessionID
        defer { Preferences.lastSessionID = previous }
        let fixture = SendFixture()
        let chat = ChatModel(api: fixture.api)
        chat.send("準備中")
        let turn = try XCTUnwrap(chat.turn)
        chat.stop()
        XCTAssertFalse(chat.sending)
        XCTAssertTrue(chat.canRestoreRequest)
        chat.resetForAccountChange()
        await turn.value
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertTrue(chat.draft.isEmpty)
        XCTAssertNil(chat.sessionID)
        XCTAssertEqual(fixture.requests, 0)
    }
}
