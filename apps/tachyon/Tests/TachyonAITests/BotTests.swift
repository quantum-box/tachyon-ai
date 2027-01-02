import Foundation
import SwiftUI
import XCTest
@testable import TachyonAI

/// Every request carries its own fixture. Tests never need credentials, shared
/// mutable handlers, a running server or an actual model call.
private final class FixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.host == "bot.invalid",
              let code = request.value(forHTTPHeaderField: "X-Code").flatMap(Int.init),
              let base64 = request.value(forHTTPHeaderField: "X-Payload"),
              let data = Data(base64Encoded: base64) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        if code < 0 {
            client?.urlProtocol(self, didFailWithError: URLError(URLError.Code(rawValue: code)))
            return
        }
        let stream = request.httpMethod == "POST" && url.lastPathComponent == "messages"
        let mime = stream ? "text/event-stream" : "application/json"
        if stream && request.value(forHTTPHeaderField: "Accept") != mime {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": mime])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if data.count > 0 {
            let split = data.count / 2
            client?.urlProtocol(self, didLoad: data.prefix(split))
            client?.urlProtocol(self, didLoad: data.suffix(data.count - split))
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
private final class Fixture {
    struct Call {
        var method: String
        var path: String
        var query: [String: String]
        var body: [String: Any]
        var key: String { method + " " + path }
    }

    static let bot = #"{"id":"b_1","name":"相談役","description":"相談","visibility":"private","can_edit":true}"#
    static let other = #"{"id":"b_2","name":"計画","description":"","visibility":"tenant","can_edit":false}"#
    static let list = #"{"bots":[\#(bot),\#(other)],"unread":["b_1"]}"#
    static let empty = #"{"messages":[],"has_earlier":false,"answering":false}"#
    static let activity = """
        {"mail_enabled":false,"mail_available":true,"schedule_available":true,
         "follow_ups":[],"last_check_items":0}
        """
    static let reply = """
        {"messages":[{"type":"user","text":"質問"},{"type":"say","text":"答え"}],
         "start":"c-1","has_earlier":false,"answering":false}
        """
    var calls: [Call] = []
    var history = empty
    var list = Fixture.list
    var canPreview = true
    var stream = """
        : heartbeat

        data: {"type":"user","text":"質問"}

        data: {"type":"say","text":"答"}

        data:{"type":"say","text":"え"}

        data: {"type":"done"}


        """
    var status = 200
    var afterSend = reply
    var onCall: ((Call) async -> (Int, String)?)?

    private let session: URLSession
    init() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        session = URLSession(configuration: config)
    }

    func makeAPI() -> BotAPI {
        BotAPI(session: session, canPreviewHistory: { [self] in canPreview }) { [self] method, path, query, body in
            let call = Call(method: method, path: path, query: query, body: body ?? [:])
            calls.append(call)
            let (code, payload): (Int, String)
            if let custom = await onCall?(call) {
                (code, payload) = custom
            } else {
                switch call.key {
                case "GET v1/ai/bots": (code, payload) = (200, list)
                case "POST v1/ai/bots": (code, payload) = (201, Self.bot)
                case "PATCH v1/ai/bots/b_1": (code, payload) = (200, Self.bot)
                case "GET v1/ai/bots/b_1/messages": (code, payload) = (200, history)
                case "POST v1/ai/bots/b_1/messages":
                    history = afterSend
                    (code, payload) = (status, stream)
                case "GET v1/ai/bots/b_1/memories":
                    (code, payload) = (200, #"{"memories":[{"id":"m_1","text":"内容"}]}"#)
                case "DELETE v1/ai/bots/b_1", "DELETE v1/ai/bots/b_1/memories/m_1",
                     "POST v1/ai/bots/b_1/read", "PUT v1/ai/bots/b_1/notices/n_1/rating":
                    (code, payload) = (204, "")
                case "GET v1/ai/bots/b_1/triggers", "PATCH v1/ai/bots/b_1/triggers",
                     "PUT v1/ai/bots/b_1/schedule", "DELETE v1/ai/bots/b_1/schedule",
                     "DELETE v1/ai/bots/b_1/follow-ups/f_1":
                    (code, payload) = (200, Self.activity)
                default:
                    XCTFail("Unexpected request \(call.key)")
                    throw URLError(.badURL)
                }
            }
            var request = URLRequest(url: URL(string: "https://bot.invalid/" + path)!)
            request.httpMethod = method
            request.setValue(String(code), forHTTPHeaderField: "X-Code")
            request.setValue(Data(payload.utf8).base64EncodedString(), forHTTPHeaderField: "X-Payload")
            return request
        }
    }

    func open() async throws -> (BotLibrary, BotChat) {
        let library = BotLibrary(api: makeAPI())
        await library.refresh()
        library.open("b_1")
        let chat = try XCTUnwrap(library.chat)
        await chat.refresh()
        return (library, chat)
    }

    func send(_ chat: BotChat) async throws {
        chat.draft = " 質問\n"
        chat.send()
        XCTAssertFalse(chat.canSend)
        chat.send("二重送信")
        let turn = try XCTUnwrap(chat.stream)
        await turn.value
        XCTAssertFalse(chat.sending)
        XCTAssertEqual(calls.filter { $0.key == "POST v1/ai/bots/b_1/messages" }.count, 1)
    }
}

@MainActor
final class BotTests: XCTestCase {
    func testPrivateTemplateAndContractLimits() {
        var draft = BotDraft()
        XCTAssertEqual(draft.fields["visibility"] as? String, "private")
        XCTAssertNil(draft.validationError)
        draft.name = " \n "
        XCTAssertNotNil(draft.validationError)
        draft.name = "   名前\n"
        XCTAssertEqual(draft.fields["name"] as? String, "名前")
        draft.description = String(repeating: "あ", count: 1024)
        draft.instructions = String(repeating: "あ", count: 10922)
        XCTAssertNil(draft.validationError)
        draft.instructions += "あ"
        XCTAssertNotNil(draft.validationError)
        draft.instructions = ""
        draft.description += "あ"
        XCTAssertNotNil(draft.validationError)
        draft.description = ""
        draft.name = String(repeating: "📅", count: 121)
        XCTAssertNotNil(draft.validationError)
    }

    func testNextBotTaskUsesTheTitleAndTimeOfTheEarliestValidEvent() throws {
        func triggers(next: String) throws -> BotTriggers {
            try BotAPI.decode(Data("""
            {
              "mail_allowed": null, "mail_enabled": false, "mail_available": false,
              "schedule_available": true, "last_check_items": 0,
              "schedule": {"cron":"0 9 * * *","timezone":"Asia/Tokyo","task":"朝の予定",
                           "reads_mail":false,"next_at":"\(next)"},
              "follow_ups":[{"id":"1","due_at":"2027-01-01T12:00:00Z","reason":"後の予定"},
                            {"id":"2","due_at":"invalid","reason":"不明"},
                            {"id":"3","due_at":"2027-01-01T13:50:00+09:00","reason":"定例会議"}]
            }
            """.utf8))
        }
        let morning = try triggers(next: "2027-01-01T00:00:00Z")
        XCTAssertEqual(morning.nextTask?.title, "朝の予定")
        let afternoon = try triggers(next: "2027-01-02T00:00:00Z")
        XCTAssertEqual(afternoon.nextTask?.title, "定例会議")
        XCTAssertEqual(afternoon.nextTask?.time, "2027-01-01T13:50:00+09:00")
        XCTAssertTrue(afternoon.summary.contains(BotClock.display("2027-01-01T13:50:00+09:00")))
    }

    func testCalendarPreservesLocalTimeAndAdvancedSchedule() {
        var draft = BotScheduleDraft(schedule: nil)
        XCTAssertFalse(draft.isValid)
        XCTAssertEqual(draft.value.cron, "0 9 * * 1-5")
        draft.task = "\n  今日の相談  "
        XCTAssertEqual(draft.value.task, "今日の相談")
        XCTAssertTrue(draft.isValid)
        draft.task = String(repeating: "あ", count: 683)
        XCTAssertFalse(draft.isValid)
        for cron in ["41 23 * * 0", "0 0 * * 1-5", "*/15 9-18 * * 1,4", "5 2 1 * *"] {
            let saved = BotSchedule(cron: cron, timezone: "America/New_York", task: "確認", readsMail: true)
            let editing = BotScheduleDraft(schedule: saved)
            XCTAssertEqual(editing.value, saved)
        }
        XCTAssertEqual(BotClock.date("2026-11-01T10:30:00.000Z"), BotClock.date("2026-11-01T19:30:00+09:00"))
    }

    func testReplayIgnoresToolsAndKeepsDistinctNotices() throws {
        let json = """
            [{"type":"user","text":"質問"},
             {"type":"thinking","text":"hidden"},
             {"type":"say","agent":"child","text":"hidden"},
             {"type":"tool_call","arguments":"hidden"},
             {"type":"tool_result","text":"hidden"},
             {"type":"say","text":"答"},{"type":"say","text":"え"},
             {"type":"attempt_completion","result":"答え"},
             {"type":"say","text":"予定","notice":{"id":"n_1","read":false,"rateable":true}},
             {"type":"say","text":"警告","notice":{"id":"n_2","read":true,"rateable":false}},
             {"type":"ask","text":"選択","options":["A","B"]},
             {"type":"error","message":"失敗"},{"type":"done"}]
            """
        let chunks = try JSONDecoder().decode([BotChunk].self, from: Data(json.utf8))
        let log = BotLog(chunks)
        XCTAssertEqual(log.lines.map(\.message.text), ["質問", "答え", "予定", "警告", "選択", ""])
        XCTAssertEqual(log.lines.compactMap(\.notice?.id), ["n_1", "n_2"])
        XCTAssertEqual(log.lines[4].message.options, ["A", "B"])
        XCTAssertEqual(log.lines[5].message.failure, "失敗")
    }

    func testWhatWasWrittenAfterReadingFieldHasNothingToPress() throws {
        let json = """
            [{"type":"say","text":"[詳細](https://example.com/)を"},
             {"type":"say","text":"見ます。","field_read":true},
             {"type":"tool_call","field_read":true},
             {"type":"attempt_completion","result":"残高は1,234,567円です。","field_read":true},
             {"type":"ask","text":"どれを調べますか？","options":["A社 1,234,567円","B社"],"field_read":true},
             {"type":"ask","text":"続けますか？","options":["はい"],"field_read":false},
             {"type":"say","text":"おはよう"}]
            """
        let lines = BotLog(try BotAPI.decode(Data(json.utf8)) as [BotChunk]).lines
        XCTAssertEqual(lines.map(\.message.inertLinks), [true, true, true, false, false])
        XCTAssertEqual(lines[2].message.text, "どれを調べますか？\n\n- A社 1,234,567円\n- B社")
        XCTAssertEqual(lines.map(\.message.options), [[], [], [], ["はい"], []])

        var plain = lines[1]
        XCTAssertTrue(BotLine.sameContent(plain, lines[1]))
        plain.message.inertLinks = false
        XCTAssertFalse(BotLine.sameContent(plain, lines[1]))
    }

    func testInertLinksKeepTheirTextAndStyleButOpenNothing() {
        let source = "**残高** [詳細](https://example.com/?q=1) <https://example.com/2> ![図](https://example.com/3.png)"
        let opens = { (text: AttributedString) in text.runs.contains { $0.link != nil || $0.imageURL != nil } }
        let live = MarkdownInline.parse(source)
        let inert = MarkdownInline.parse(source, inertLinks: true)
        XCTAssertTrue(opens(live))
        XCTAssertFalse(opens(inert))
        XCTAssertEqual(String(inert.characters), String(live.characters))
        XCTAssertTrue(inert.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
    }

    func testBotListsPreserveMarkupIndentBoundariesAndFieldLinkPolicy() throws {
        let source = """
            1. **残高** [詳細](https://example.com/)
            2) ![図](https://example.com/graph.png)
              - 子
            - 親

            - 別のリスト
            本文
            """
        let blocks = MarkdownBlock.parse(source, groupLists: true)
        XCTAssertEqual(blocks.count, 5)
        guard case .list(0, let items) = blocks.first else { return XCTFail("Expected numbered list") }
        XCTAssertEqual(items.map(\.marker), ["1.", "2."])
        XCTAssertEqual(blocks[1], .list(indent: 1, items: [.init(marker: "•", text: "子")]))
        XCTAssertEqual(blocks[4], .paragraph("本文"))
        // Each item is parsed on its own, without its marker.
        let live = items.map { MarkdownInline.parse($0.text) }
        let inert = items.map { MarkdownInline.parse($0.text, inertLinks: true) }
        XCTAssertTrue(live[0].runs.contains { $0.link != nil })
        XCTAssertFalse(inert.contains { $0.runs.contains { $0.link != nil || $0.imageURL != nil } })
        XCTAssertTrue(inert[0].runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
        XCTAssertEqual(inert.map { String($0.characters) }, live.map { String($0.characters) })
        let long = String(repeating: "- 項目\n", count: 70)
        XCTAssertEqual(MarkdownBlock.parse(long, groupLists: true).count, 5)
        XCTAssertEqual(MarkdownBlock.parse(long).count, 70)
    }

    func testConsecutiveReplyBubblesShareAnAvatarButNotAcrossNoticesOrQuestions() throws {
        let json = """
            [{"type":"user","text":"明日教えて"},
             {"type":"say","text":"確認します。"},
             {"type":"tool_call","arguments":"hidden"},
             {"type":"say","text":"予約しました。"},
             {"type":"say","text":"予定","notice":{"id":"n_1","read":false,"rateable":true}},
             {"type":"say","text":"次の予定です。"},
             {"type":"user","text":"ありがとう"},{"type":"say","text":"はい。"}]
            """
        let lines = BotLog(try JSONDecoder().decode([BotChunk].self, from: Data(json.utf8))).lines
        XCTAssertEqual(lines.enumerated().map { index, line in
            line.continuesReply(after: index == 0 ? nil : lines[index - 1])
        }, [false, false, true, false, false, false, false])
    }

    func testNewChatCoveredByABotKeepsItsOriginalDraftAndProject() {
        var drafts = ChatDrafts()
        XCTAssertTrue(drafts.visibleUnsent(includeCurrent: true, projectID: nil).isEmpty)
        drafts.current.text = "前の下書き"
        drafts.switchConversation(from: nil, to: nil)
        drafts.current.text = "作業中のメモ"
        let visible = drafts.visibleUnsent(includeCurrent: true, projectID: "p_1")
        XCTAssertEqual(visible.map(\.title), ["作業中のメモ", "前の下書き"])
        XCTAssertEqual(visible.first?.id, drafts.current.id)
        XCTAssertEqual(visible.first?.projectID, "p_1")
        XCTAssertEqual(drafts.visibleUnsent(includeCurrent: false, projectID: "p_1").map(\.title), ["前の下書き"])
        XCTAssertEqual(drafts.current.text, "作業中のメモ")
        XCTAssertEqual(drafts.unsent.count, 1)
    }

    func testBotAndAgentAreDistinctAndDraftsStayLocal() async throws {
        XCTAssertNotEqual(ConversationSelection.bot("same"), ConversationSelection.agent("same"))
        let fixture = Fixture()
        let (library, chat) = try await fixture.open()
        chat.draft = "書きかけ"
        library.open("b_2")
        XCTAssertFalse(chat.canSend)
        XCTAssertFalse(try XCTUnwrap(library.chat).bot.canEdit)
        XCTAssertEqual(library.chat?.draft, "")
        library.open("b_1")
        XCTAssertEqual(library.chat?.draft, "書きかけ")
        let second = BotLibrary(api: fixture.makeAPI())
        await second.refresh()
        second.open("b_1")
        XCTAssertEqual(second.chat?.draft, "")
        fixture.list = #"{"bots":[]}"#
        await library.refresh()
        XCTAssertNil(library.chat)
        XCTAssertTrue(library.unread.isEmpty)
        XCTAssertNotNil(library.error)
    }

    func testBotBottomUsesViewportEvenWhenLastRowIsNoLongerMounted() {
        func atBottom(_ y: CGFloat, height: CGFloat = 2400) -> Bool {
            BotChatView.isAtBottom(ScrollGeometry(
                contentOffset: CGPoint(x: 0, y: y), contentSize: CGSize(width: 390, height: height),
                contentInsets: EdgeInsets(top: 0, leading: 0, bottom: 80, trailing: 0),
                containerSize: CGSize(width: 390, height: 800)))
        }
        XCTAssertTrue(atBottom(0, height: 300))
        XCTAssertTrue(atBottom(1680))
        XCTAssertTrue(atBottom(1650))
        XCTAssertFalse(atBottom(1600)) // The composer would cover the end.
        XCTAssertFalse(atBottom(80)) // Jumped two viewports in a single event.
    }

    func testOnlyAReaderFarFromTheEndIsLedBack() {
        func far(_ y: CGFloat) -> Bool {
            BotChatView.isFar(ScrollGeometry(
                contentOffset: CGPoint(x: 0, y: y), contentSize: CGSize(width: 390, height: 2400),
                contentInsets: EdgeInsets(top: 0, leading: 0, bottom: 80, trailing: 0),
                containerSize: CGSize(width: 390, height: 800)))
        }
        XCTAssertFalse(far(1680))
        XCTAssertFalse(far(1400))
        XCTAssertTrue(far(1200))
    }

    func testReopenShowsPrivateHistoryBeforeRefreshButCannotActOnIt() async throws {
        let fixture = Fixture()
        fixture.history = """
            {"messages":[{"type":"say","text":"新着","field_read":true,
             "notice":{"id":"n_1","read":false,"rateable":true}}],
             "start":"c-old","has_earlier":true,"answering":false}
            """
        let (library, first) = try await fixture.open()
        let row = try XCTUnwrap(first.log.lines.last)
        first.draft = "下書き"
        library.open("b_2")
        library.open("b_1")
        let chat = try XCTUnwrap(library.chat)
        XCTAssertFalse(chat === first)
        XCTAssertEqual(chat.log.lines.last?.id, row.id)
        XCTAssertEqual(chat.log.lines.last?.message.raw, "")
        XCTAssertEqual(chat.log.lines.last?.message.inertLinks, true)
        XCTAssertFalse(chat.loaded)
        XCTAssertNil(chat.before)
        XCTAssertNil(chat.lastUnread)
        XCTAssertFalse(chat.canSend)
        let count = fixture.calls.count
        chat.send()
        await chat.rate(try XCTUnwrap(row.notice), "good")
        await chat.markRead(through: "n_1")
        await chat.readEarlier()
        XCTAssertEqual(fixture.calls.count, count)
        await chat.refresh()
        XCTAssertEqual(fixture.calls.last { $0.path.hasSuffix("/messages") }?.query, ["limit": "30"])
        XCTAssertEqual(chat.log.lines.last?.id, row.id)
        XCTAssertEqual(chat.before, "c-old")
        XCTAssertEqual(chat.lastUnread, "n_1")
        XCTAssertTrue(chat.canSend)
        library.close()
        fixture.history = Fixture.reply
        library.open("b_1")
        let changed = try XCTUnwrap(library.chat)
        await changed.refresh()
        XCTAssertEqual(changed.log.lines.map(\.message.text), ["質問", "答え"])
        XCTAssertNil(changed.before)
        await changed.refresh()
        XCTAssertEqual(fixture.calls.last { $0.path.hasSuffix("/messages") }?.query, ["from": "c-1"])
    }

    func testBotSearchIsPrivateReadOnlyAndRechecksPermissionAfterTheRead() async throws {
        let fixture = Fixture()
        let library = BotLibrary(api: fixture.makeAPI())
        await library.refresh()
        fixture.history = """
            {"messages":[{"type":"user","text":"予定は？"},{"type":"tool_result","text":"非公開の予定"},
             {"type":"say","text":"今日の予定です。"}],"has_earlier":false,"answering":false}
            """
        let results = try await library.searchRecentMessages("b_1", term: "予定")
        XCTAssertEqual(results, ["今日の予定です。", "予定は？"])
        let shared = try await library.searchRecentMessages("b_2", term: "予定")
        XCTAssertTrue(shared.isEmpty)
        XCTAssertEqual(fixture.calls.map(\.key), ["GET v1/ai/bots", "GET v1/ai/bots/b_1/messages"])
        XCTAssertTrue(library.unread.contains("b_1"))
        XCTAssertNil(library.chat)
        fixture.onCall = { [weak fixture] _ in
            fixture?.canPreview = false
            return nil
        }
        let result = try await library.searchRecentMessages("b_1", term: "予定")
        XCTAssertTrue(result.isEmpty)
    }

    func testPreviewLifetimeStartsAtSuccessfulReadAndDoesNotCrossContexts() async throws {
        let fixture = Fixture()
        fixture.history = Fixture.reply
        var now = ContinuousClock.now
        let library = BotLibrary(api: fixture.makeAPI(), now: { now })
        await library.refresh()
        library.open("b_1")
        await library.chat?.refresh()
        now += .seconds(59)
        library.close()
        library.open("b_1")
        XCTAssertEqual(library.chat?.log.lines.count, 2)
        library.close()
        now += .seconds(1)
        library.open("b_1")
        XCTAssertEqual(library.chat?.log.lines.count, 0)
        await library.chat?.refresh()
        library.close()
        let otherAccount = BotLibrary(api: fixture.makeAPI())
        await otherAccount.refresh()
        otherAccount.open("b_1")
        XCTAssertEqual(otherAccount.chat?.log.lines.count, 0)
        fixture.canPreview = false
        library.open("b_1")
        XCTAssertEqual(library.chat?.log.lines.count, 0)
        await library.chat?.refresh()
        fixture.canPreview = true
        library.close()
        library.open("b_1")
        XCTAssertEqual(library.chat?.log.lines.count, 0)
    }

    func testPreviewErasedOnAccessLossDeletionOrRevalidationFailure() async throws {
        for code in [401, 403, 404, 503] {
            let fixture = Fixture()
            fixture.history = Fixture.reply
            let (library, _) = try await fixture.open()
            library.close()
            library.open("b_1")
            let chat = try XCTUnwrap(library.chat)
            XCTAssertFalse(chat.log.lines.isEmpty)
            fixture.onCall = { _ in (code, "{}") }
            await chat.refresh()
            XCTAssertTrue(chat.log.lines.isEmpty)
            XCTAssertTrue(chat.needsRefresh)
            library.close()
            library.open("b_1")
            XCTAssertEqual(library.chat?.log.lines.count, 0)
        }
        let fixture = Fixture()
        fixture.history = Fixture.reply
        let (library, _) = try await fixture.open()
        try await library.delete("b_1")
        await library.refresh()
        library.open("b_1")
        XCTAssertEqual(library.chat?.log.lines.count, 0)
    }

    func testStalledHistoryIsReadAgainOnceAndThenReported() async throws {
        let stalled = URLError.Code.timedOut.rawValue
        let fixture = Fixture()
        fixture.history = Fixture.reply
        let library = BotLibrary(api: fixture.makeAPI())
        await library.refresh()
        library.open("b_1")
        let chat = try XCTUnwrap(library.chat)
        let reads = { fixture.calls.filter { $0.key == "GET v1/ai/bots/b_1/messages" }.count }

        fixture.onCall = { $0.path.hasSuffix("/messages") ? (stalled, "") : nil }
        await chat.refresh()
        XCTAssertEqual(reads(), 2)
        XCTAssertFalse(chat.loaded)
        XCTAssertTrue(chat.needsRefresh)
        XCTAssertEqual(chat.error, "サーバーから応答がありません。もう一度お試しください。")

        fixture.onCall = { call in
            call.path.hasSuffix("/messages") && reads() == 3 ? (stalled, "") : nil
        }
        await chat.refresh()
        XCTAssertEqual(reads(), 4)
        XCTAssertTrue(chat.loaded)
        XCTAssertNil(chat.error)
        XCTAssertEqual(chat.log.lines.map(\.message.text), ["質問", "答え"])
    }

    func testStalledWriteIsNotRepeated() async throws {
        let fixture = Fixture()
        let (library, _) = try await fixture.open()
        fixture.onCall = { $0.method == "DELETE" ? (URLError.Code.timedOut.rawValue, "") : nil }
        do {
            try await library.delete("b_1")
            XCTFail("The failure was hidden")
        } catch {}
        XCTAssertEqual(fixture.calls.filter { $0.method == "DELETE" }.count, 1)
    }

    func testAccessLossOnListOrOlderPageInvalidatesHistory() async throws {
        for list in [true, false] {
            let fixture = Fixture()
            fixture.history = Fixture.reply.replacingOccurrences(of: #""has_earlier":false"#, with: #""has_earlier":true"#)
            let (library, chat) = try await fixture.open()
            fixture.onCall = { _ in (403, "{}") }
            if list { await library.refresh() } else { await chat.readEarlier() }
            XCTAssertTrue(chat.log.lines.isEmpty)
            XCTAssertNil(chat.before)
            XCTAssertFalse(chat.canWrite)
            library.close()
            library.open("b_1")
            XCTAssertEqual(library.chat?.log.lines.count, 0)
        }
    }

    func testPreviewBoundsExcludeOldRowsAndOversizedReplies() throws {
        let log = BotLog((1...65).map { .user("行\($0)") })
        let preview = try XCTUnwrap(BotHistoryPreview(id: "test", expires: .now, log: log))
        XCTAssertEqual(preview.log.lines.count, 60)
        XCTAssertEqual(preview.log.lines.first?.message.text, "行6")
        XCTAssertEqual(preview.log.lines.last?.id, log.lines.last?.id)
        let large = BotLog([.user(String(repeating: "あ", count: 180_000))])
        XCTAssertNil(BotHistoryPreview(id: "test", expires: .now, log: large))
    }

    func testSharedMissingAndUnfinishedChatsNeverProvideAPreview() async throws {
        let fixture = Fixture()
        fixture.history = Fixture.reply
        let (library, _) = try await fixture.open()
        library.close()
        fixture.list = Fixture.list.replacingOccurrences(of: "private", with: "tenant")
        await library.refresh()
        library.open("b_1")
        XCTAssertEqual(library.chat?.log.lines.count, 0)
        await library.chat?.refresh()
        library.close()
        fixture.list = Fixture.list
        await library.refresh()
        library.open("b_1")
        XCTAssertEqual(library.chat?.log.lines.count, 0)
        await library.chat?.refresh()
        fixture.list = #"{"bots":[]}"#
        await library.refresh()
        fixture.list = Fixture.list
        await library.refresh()
        library.open("b_1")
        XCTAssertEqual(library.chat?.log.lines.count, 0)
        fixture.history = Fixture.reply.replacingOccurrences(of: #""answering":false"#, with: #""answering":true"#)
        await library.chat?.refresh()
        library.close()
        library.open("b_1")
        XCTAssertEqual(library.chat?.log.lines.count, 0)
    }

    func testCreationOpensChatAndDeletionDropsDraft() async throws {
        let fixture = Fixture()
        let library = BotLibrary(api: fixture.makeAPI())
        library.sheet = .create
        try await library.save(BotDraft(), editing: nil)
        XCTAssertNil(library.sheet)
        XCTAssertEqual(library.chat?.bot.id, "b_1")
        XCTAssertEqual(fixture.calls.first?.body["visibility"] as? String, "private")
        library.chat?.draft = "pending"
        try await library.save(BotDraft(), editing: "b_1")
        XCTAssertEqual(library.chat?.draft, "pending")
        try await library.delete("b_1")
        XCTAssertNil(library.chat)
        XCTAssertTrue(library.items.isEmpty)
        await library.refresh()
        library.open("b_1")
        XCTAssertEqual(library.chat?.draft, "")
    }

    func testStreamAndReplayContainOneReplyAndNoAgentOptions() async throws {
        let fixture = Fixture()
        let (_, chat) = try await fixture.open()
        try await fixture.send(chat)
        XCTAssertEqual(chat.log.lines.map(\.message.text), ["質問", "答え"])
        XCTAssertTrue(chat.canWrite)
        XCTAssertNil(chat.error)
        let body = try XCTUnwrap(fixture.calls.first(where: { $0.method == "POST" })?.body)
        XCTAssertEqual(body as? [String: String], ["message":"質問"])
        let ids = chat.log.lines.map(\.id)
        await chat.refresh()
        XCTAssertEqual(chat.log.lines.map(\.id), ids)
        XCTAssertEqual(fixture.calls.last(where: { $0.path.hasSuffix("messages") })?.query, ["from": "c-1"])
    }

    func testDisconnectedStreamRecoversFromHistoryWithoutReplay() async throws {
        let fixture = Fixture()
        fixture.stream = "data: {\"type\":\"say\",\"text\":\"途\"}\n\n"
        let (_, chat) = try await fixture.open()
        try await fixture.send(chat)
        XCTAssertEqual(chat.log.lines.map(\.message.text), ["質問", "答え"])
        XCTAssertNil(chat.error)
        XCTAssertEqual(chat.draft, "")
    }

    func testOptimisticBotSendSurvivesEchoAndDifferentPersistedAnswer() async throws {
        let fixture = Fixture()
        fixture.afterSend = Fixture.reply.replacingOccurrences(of: "答え", with: "保存した答え")
        let (_, chat) = try await fixture.open()
        let count = fixture.calls.count
        chat.draft = "質問"
        chat.send()
        let id = try XCTUnwrap(chat.log.lines.last?.id)
        XCTAssertTrue(chat.submitting)
        XCTAssertEqual(chat.log.lines.map(\.message.text), ["質問"])
        XCTAssertTrue(chat.draft.isEmpty)
        XCTAssertEqual(fixture.calls.count, count)
        chat.draft = "次のメモ"
        chat.send()
        fixture.onCall = { [weak chat] call in
            if call.method == "GET", call.path.hasSuffix("/messages") {
                XCTAssertEqual(chat?.log.lines.map(\.message.text), ["質問", "答え"])
                XCTAssertEqual(chat?.log.lines.first?.id, id)
                XCTAssertNil(chat?.log.lines.first?.message.delivery)
                XCTAssertFalse(chat?.canSend ?? true)
            }
            return nil
        }
        await chat.stream?.value
        XCTAssertEqual(chat.log.lines.map(\.message.text), ["質問", "保存した答え"])
        XCTAssertEqual(chat.log.lines.first?.id, id)
        XCTAssertEqual(chat.draft, "次のメモ")
        XCTAssertTrue(chat.canSend)
        XCTAssertEqual(fixture.calls.filter { $0.method == "POST" }.count, 1)
    }

    func testRejectedMessageAndNewDraftSurviveSwitchAndRetryOnce() async throws {
        let fixture = Fixture()
        fixture.status = 429
        fixture.afterSend = Fixture.empty
        let (library, chat) = try await fixture.open()
        chat.draft = "質問"
        chat.send()
        let id = try XCTUnwrap(chat.log.lines.last?.id)
        chat.draft = "次のメモ"
        await chat.stream?.value
        XCTAssertEqual(chat.failedSends.first?.user.id, id)
        XCTAssertTrue(chat.failedSends.first?.user.delivery?.canRetry == true)
        chat.restoreSend(id)
        XCTAssertEqual(chat.draft, "次のメモ")
        library.open("b_2")
        XCTAssertNil(library.chat?.failedSends.first?.user)
        library.open("b_1")
        let reopened = try XCTUnwrap(library.chat)
        reopened.retrySend(id)
        XCTAssertNil(reopened.stream)
        await reopened.refresh()
        fixture.status = 200
        fixture.afterSend = Fixture.reply
        reopened.retrySend(id)
        reopened.retrySend(id)
        XCTAssertNil(reopened.failedSends.first?.user)
        XCTAssertEqual(reopened.log.lines.last?.id, id)
        await reopened.stream?.value
        XCTAssertEqual(reopened.log.lines.first?.id, id)
        XCTAssertEqual(reopened.log.lines.map(\.message.text), ["質問", "答え"])
        XCTAssertEqual(reopened.draft, "次のメモ")
        XCTAssertEqual(fixture.calls.filter { $0.method == "POST" }.count, 2)
    }

    func testStaleHistoryDuringTurnCannotEraseTheOptimisticRowOrEnableResend() async throws {
        let fixture = Fixture()
        fixture.history = Fixture.reply
        fixture.afterSend = Fixture.reply.replacingOccurrences(of: #""answering":false"#, with: #""answering":true"#)
        let (_, chat) = try await fixture.open()
        chat.draft = "質問"
        chat.send()
        let id = try XCTUnwrap(chat.log.lines.last?.id)
        await chat.stream?.value
        XCTAssertEqual(chat.log.lines.map(\.message.text), ["質問", "答え", "質問", "答え"])
        XCTAssertFalse(chat.canWrite)
        XCTAssertNil(chat.failedSends.first?.user)
        XCTAssertNil(chat.historyPreview)
        fixture.history = """
            {"messages":[{"type":"user","text":"質問"},{"type":"say","text":"答え"},
              {"type":"user","text":"質問"},{"type":"say","text":"新しい答え"}],
             "start":"c-1","has_earlier":false,"answering":false}
            """
        await chat.refresh()
        XCTAssertTrue(chat.canWrite)
        XCTAssertEqual(chat.log.lines.map(\.message.text), ["質問", "答え", "質問", "新しい答え"])
        XCTAssertEqual(chat.log.lines.last(where: { $0.message.role == .user })?.id, id)
        XCTAssertEqual(fixture.calls.filter { $0.method == "POST" }.count, 1)
    }

    func testUncertainBotSendCannotBeRetriedAndPreservesExistingDraft() async throws {
        let fixture = Fixture()
        fixture.status = 502
        fixture.afterSend = Fixture.empty
        let (_, chat) = try await fixture.open()
        chat.draft = "メモ"
        chat.send("質問")
        await chat.stream?.value
        let failed = try XCTUnwrap(chat.failedSends.first?.user)
        guard case .unconfirmed = failed.delivery else { return XCTFail("Missing uncertainty") }
        chat.retrySend(failed.id)
        XCTAssertEqual(chat.draft, "メモ")
        XCTAssertEqual(fixture.calls.filter { $0.method == "POST" }.count, 1)
        fixture.history = Fixture.reply
        await chat.refresh()
        XCTAssertNil(chat.failedSends.first?.user)
        XCTAssertEqual(chat.log.lines.first?.id, failed.id)
    }

    func testPendingRatingIsVisibleDuringRequestAndRollsBackOnFailure() async throws {
        let fixture = Fixture()
        fixture.history = """
            {"messages":[{"type":"say","text":"お知らせ","notice":
              {"id":"n_1","read":true,"rateable":true,"rating":"bad"}}],
             "has_earlier":false,"answering":false}
            """
        let (library, chat) = try await fixture.open()
        let notice = try XCTUnwrap(chat.log.lines.first?.notice)
        fixture.onCall = { [weak chat] call in
            guard call.method == "PUT" else { return nil }
            XCTAssertEqual(chat?.displayedRating(notice), "good")
            XCTAssertEqual(chat?.historyPreview?.log.lines.first?.notice?.rating, "bad")
            return (500, "{}")
        }
        await chat.rate(notice, "good")
        XCTAssertEqual(library.chat?.displayedRating(notice), "bad")
        XCTAssertNil(chat.rating)
        XCTAssertNotNil(chat.error)
    }

    func testReopeningAfterInterruptedSendMatchesOnlyMessagesAfterServerAnchor() async throws {
        let fixture = Fixture()
        fixture.history = """
            {"messages":[{"type":"user","text":"同じ文","message_id":"old"},
              {"type":"user","text":"同じ文","message_id":"anchor"}],
             "start":"c-1","has_earlier":false,"answering":false}
            """
        let (library, chat) = try await fixture.open()
        XCTAssertEqual(chat.log.lines.last?.serverMessageID, "anchor")
        chat.draft = "同じ文"
        chat.send()
        let id = try XCTUnwrap(chat.log.lines.last?.id)
        let turn = try XCTUnwrap(chat.stream)
        library.close()
        await turn.value
        library.open("b_1")
        let reopened = try XCTUnwrap(library.chat)
        await reopened.refresh()
        XCTAssertEqual(reopened.failedSends.first?.id, id)
        XCTAssertNil(reopened.stream)
        // The oldest turn slipped off the first page, so the count did not grow.
        fixture.history = """
            {"messages":[{"type":"user","text":"同じ文","message_id":"anchor"},
              {"type":"user","text":"同じ文","message_id":"new"}],
             "start":"c-2","has_earlier":true,"answering":false}
            """
        await reopened.refresh()
        XCTAssertTrue(reopened.failedSends.isEmpty)
        XCTAssertEqual(reopened.log.lines.last?.id, id)
        XCTAssertNotEqual(reopened.log.lines.first?.id, id)
        XCTAssertEqual(reopened.log.lines.last?.serverMessageID, "new")
        XCTAssertFalse(fixture.calls.contains { $0.method == "POST" })
    }

    func testBotAccessLossErasesHistoryAndRetainsOwnUnsentText() async throws {
        let fixture = Fixture()
        fixture.status = 403
        fixture.history = Fixture.reply
        let (library, chat) = try await fixture.open()
        chat.draft = "まだ送っていない文章"
        chat.send()
        await chat.stream?.value
        XCTAssertEqual(chat.draft, "まだ送っていない文章")
        XCTAssertTrue(chat.log.lines.isEmpty)
        XCTAssertTrue(chat.failedSends.isEmpty)
        XCTAssertFalse(chat.canWrite)
        XCTAssertNil(chat.historyPreview)
        XCTAssertTrue(library.chat === chat)
    }

    func testConflictRestoresTextAndDoesNotRetry() async throws {
        let fixture = Fixture()
        fixture.status = 409
        fixture.stream = #"{"message":"conflict"}"#
        fixture.afterSend = Fixture.empty
        let (_, chat) = try await fixture.open()
        try await fixture.send(chat)
        XCTAssertTrue(chat.log.lines.isEmpty)
        XCTAssertTrue(chat.canSend)
        XCTAssertEqual(chat.draft, "質問")
        XCTAssertTrue(chat.error?.contains("前のメッセージ") == true)
    }

    func testReadThroughNewestNoticeAndWithdrawRating() async throws {
        let fixture = Fixture()
        fixture.history = """
            {"messages":[
             {"type":"say","text":"過去","notice":{"id":"n_0","read":false,"rateable":false}},
             {"type":"say","text":"新着","notice":{"id":"n_1","read":false,"rateable":true}}],
             "has_earlier":false,"answering":false}
            """
        let (library, chat) = try await fixture.open()
        XCTAssertEqual(chat.lastUnread, "n_1")
        await chat.markRead(through: "n_0")
        XCTAssertTrue(library.unread.contains("b_1"))
        XCTAssertFalse(fixture.calls.contains { $0.path.hasSuffix("read") })
        await chat.markRead(through: "n_1")
        XCTAssertEqual(fixture.calls.last?.body["notice_id"] as? String, "n_1")
        XCTAssertTrue(library.unread.isEmpty)
        XCTAssertNil(chat.lastUnread)
        let count = fixture.calls.count
        await chat.rate(try XCTUnwrap(chat.log.lines.first?.notice), "bad")
        XCTAssertEqual(fixture.calls.count, count)
        await chat.rate(try XCTUnwrap(chat.log.lines.last?.notice), "good")
        XCTAssertEqual(chat.log.lines.last?.notice?.rating, "good")
        await chat.rate(try XCTUnwrap(chat.log.lines.last?.notice), "good")
        XCTAssertTrue(fixture.calls.last?.body["rating"] is NSNull)
        XCTAssertNil(chat.log.lines.last?.notice?.rating)
    }

    func testPaginationKeepsAnchorAndRevokedAccessErasesMessages() async throws {
        let fixture = Fixture()
        fixture.history = Fixture.reply.replacingOccurrences(of: #""has_earlier":false"#, with: #""has_earlier":true"#)
        fixture.onCall = { call in
            guard call.query["before"] != nil else { return nil }
            XCTAssertEqual(call.query, ["limit":"30", "before":"c-1"])
            return (200, #"{"messages":[{"type":"user","text":"前"}],"start":"c-0","has_earlier":false,"answering":false}"#)
        }
        let (_, chat) = try await fixture.open()
        XCTAssertEqual(chat.before, "c-1")
        await chat.readEarlier()
        await chat.refresh()
        XCTAssertEqual(chat.earlier.map(\.message.text), ["前"])
        XCTAssertEqual(chat.log.lines.map(\.message.text), ["質問", "答え"])
        XCTAssertNil(chat.before)
        fixture.onCall = { _ in (403, #"{"message":"private"}"#) }
        await chat.refresh()
        XCTAssertTrue(chat.earlier.isEmpty)
        XCTAssertTrue(chat.log.lines.isEmpty)
        XCTAssertFalse(chat.canWrite)
        XCTAssertFalse(chat.error?.contains("private") == true)
    }

    func testTriggerWritesAndMemoryUseDistinctRoutesAndNarrowBodies() async throws {
        let fixture = Fixture()
        let api = fixture.makeAPI()
        let memory = try await api.memories("b_1")
        XCTAssertEqual(memory.map(\.text), ["内容"])
        try await api.forget("b_1", memory: "m_1")
        _ = try await api.change("b_1", .pause(true))
        XCTAssertEqual(fixture.calls.last?.body as? [String: Bool], ["paused":true])
        _ = try await api.change("b_1", .mail(false))
        XCTAssertEqual(fixture.calls.last?.body as? [String: Bool], ["mail_enabled":false])
        let schedule = BotSchedule(cron: "0 9 * * 1-5", timezone: "Asia/Tokyo", task: "確認", readsMail: false)
        _ = try await api.change("b_1", .schedule(schedule))
        XCTAssertEqual(fixture.calls.last?.body["reads_mail"] as? Bool, false)
        XCTAssertEqual(fixture.calls.last?.body["timezone"] as? String, "Asia/Tokyo")
        _ = try await api.change("b_1", .clearSchedule)
        _ = try await api.change("b_1", .cancelFollowUp("f_1"))
        XCTAssertEqual(fixture.calls.last?.key, "DELETE v1/ai/bots/b_1/follow-ups/f_1")
    }

    func testMixedCursorsAndUnsafePathsAreRejectedLocally() async {
        let fixture = Fixture()
        let api = fixture.makeAPI()
        for id in ["", ".", "..", "b/other", "b%2Fother", "bot?key", "b#f"] {
            do { try await api.delete(id); XCTFail("Invalid path accepted") } catch {}
        }
        do {
            _ = try await api.history("b_1", from: "c1", before: "c2")
            XCTFail("Ambiguous history range")
        } catch {}
        XCTAssertTrue(fixture.calls.isEmpty)
    }

    func testMacRequestsUseOnlyTheExplicitBriefAndCurrentRequestIdentifier() async throws {
        let fixture = Fixture()
        let api = fixture.makeAPI()
        let idle = #"{"id":"m_1","label":"Work","state":"idle","updated_at":"now"}"#
        let queued = #"{"id":"m_1","label":"Work","state":"queued","request_id":"q_1","file_name":"src/a.js","instruction":"Add sum","updated_at":"now"}"#
        fixture.onCall = { call in
            XCTAssertEqual(call.path, "v1/ai/bots/b_1/mac-requests")
            XCTAssertTrue(call.query.isEmpty)
            if call.method == "GET" { return (200, #"{"destinations":[\#(idle)]}"#) }
            XCTAssertEqual(call.method, "POST")
            return (200, #"{"destination":\#(queued)}"#)
        }
        let list = try await api.macRequests("b_1")
        let mac = try XCTUnwrap(list.first)
        let brief = BotMacBrief(file: "src/a.js", instruction: "  Add sum \n")
        let receipt = try await api.manageMac("b_1", .submit(mac, brief))
        let sent = try XCTUnwrap(fixture.calls.last)
        XCTAssertEqual(Set(sent.body.keys), ["action", "destination_id", "file_name", "instruction", "previous_id"])
        XCTAssertTrue(sent.body["previous_id"] is NSNull)
        XCTAssertEqual(sent.body["instruction"] as? String, "Add sum")
        XCTAssertEqual(receipt?.state, .queued)
        XCTAssertEqual(receipt?.requestId, "q_1")
        let next = BotMacAction.submit(try XCTUnwrap(receipt), brief)
        XCTAssertEqual(next.fields["previous_id"] as? String, "q_1")
        _ = try await api.manageMac("b_1", .cancel("m_1", "q_1"))
        XCTAssertEqual(fixture.calls.last?.body as? [String: String],
                       ["action": "cancel", "destination_id": "m_1", "request_id": "q_1"])
        #if os(macOS) && SWIFT_PACKAGE
        do {
            _ = try await api.manageMac("b_1", .poll("m_1", key: "synthetic"))
            XCTFail("Device key accepted without an authenticated first-party origin")
        } catch TachyonAPI.APIError.badResponse {}
        #endif
    }

    func testFriendsNeverUseTheChatOrExposeAnUnreleasedAnswer() async throws {
        let fixture = Fixture()
        let (library, chat) = try await fixture.open()
        let api = chat.api
        let friends = chat.friends
        let inbox = """
        {"friends":[{"id":"bf_1","status":"accepted","peer_bot_id":"bot_2",
        "peer_name":"相談相手","peer_owner_id":"us_2","pending_questions":1,
        "latest_at":"2026-12-20T10:01:00Z"}],"exchanges":[
        {"id":"ex_1","sent_by_me":false,"question":"いつ？","outcome":"pending",
        "answer":"not released","allow_repeat":true,"created_at":"2026-12-20T10:01:00Z"},
        {"id":"ex_2","sent_by_me":true,"question":"いつ？","outcome":"automatic",
        "answer":"明日","created_at":"2026-12-20T10:00:00Z"},
        {"id":"ex_3","sent_by_me":false,"question":"集合？","outcome":"answered",
        "answer":"駅","allow_repeat":true,"created_at":"2026-12-20T09:00:00Z"}]}
        """
        fixture.onCall = { call in
            guard call.path == "v1/ai/bots/b_1/friends" else { XCTFail("Peer text must not reach a turn"); return nil }
            if call.method == "GET" { return (200, inbox) }
            return (200, #"{"friendship_id":"bf_1","exchange_id":"ex_1"}"#)
        }
        await friends.refresh()
        XCTAssertEqual(friends.waiting, 1)
        XCTAssertTrue(friends.exchanges.isEmpty)
        await friends.select("bf_1")
        XCTAssertEqual(fixture.calls.last?.query, ["friendship_id": "bf_1"])
        XCTAssertEqual(friends.exchanges.filter(\.canAnswer).map(\.id), ["ex_1"])
        XCTAssertEqual(friends.exchanges.filter(\.repeats).map(\.id), ["ex_3"])
        XCTAssertEqual(friends.exchanges.compactMap(\.delivered), ["明日", "駅"])
        var draft = BotFriendDraft()
        XCTAssertFalse(draft.valid)
        draft.text = String(repeating: "駅", count: 683)
        XCTAssertFalse(draft.valid)
        draft.text = "  いつ？  "
        let key = draft.request
        for _ in 0..<2 {
            _ = try await api.manageFriends("b_1", .ask("bf_1", request: draft.request, question: draft.body))
            XCTAssertEqual(fixture.calls.last?.body["request_id"] as? String,
                           key.uuidString.lowercased().replacingOccurrences(of: "-", with: ""))
        }
        draft.text += "変更"
        XCTAssertNotEqual(draft.request, key)
        _ = try await api.manageFriends("b_1", .answer("bf_1", exchange: "ex_1", answer: draft.body,
                                                       repeatAnswer: draft.repeatAnswer))
        XCTAssertEqual(fixture.calls.last?.body["allow_repeat"] as? Bool, false)
        XCTAssertEqual(Set(try XCTUnwrap(fixture.calls.last?.body).keys),
                       ["action", "friendship_id", "exchange_id", "answer", "allow_repeat"])
        await friends.send(.revoke("bf_1", exchange: "ex_3"))
        library.close()
        XCTAssertTrue(friends.exchanges.isEmpty)
        let count = fixture.calls.count
        await friends.send(.remove("bf_1"))
        XCTAssertEqual(fixture.calls.count, count)
    }

    func testFriendCandidatesAreNamedAndLeaveOnceRequested() async throws {
        let fixture = Fixture()
        let (_, chat) = try await fixture.open()
        let friends = chat.friends
        var requested = false
        var enabled = true
        fixture.onCall = { call in
            if call.path == "v1/ai/bots/b_1/friends/candidates" {
                return (200, """
                {"enabled":\(enabled),"candidates":[{"bot_id":"bot_2","bot_name":"経理",
                "owner_id":"us_2","owner_name":"佐藤"}]}
                """)
            }
            let row = """
            {"id":"bf_1","status":"outgoing","peer_bot_id":"bot_2","peer_name":null,
            "peer_owner_id":null,"pending_questions":0,"latest_at":"2026-12-25T00:00:00Z"}
            """
            return (200, #"{"friends":["# + (requested ? row : "") + #"],"exchanges":[]}"#)
        }
        await friends.refresh()
        XCTAssertNil(friends.invitable)
        await friends.loadCandidates()
        XCTAssertEqual(friends.invitable?.map(\.ownerName), ["佐藤"])
        requested = true
        await friends.refresh()
        XCTAssertEqual(friends.invitable, [])
        XCTAssertEqual(friends.name(try XCTUnwrap(friends.friends.first)), "佐藤")
        enabled = false
        await friends.loadCandidates()
        XCTAssertNil(friends.invitable)
    }

    func testFriendsHideAfterUnsharingAndOnOlderServers() async throws {
        let fixture = Fixture()
        let (library, chat) = try await fixture.open()
        fixture.onCall = { _ in (404, "{}") }
        await chat.friends.refresh()
        XCTAssertTrue(chat.friends.unavailable)
        XCTAssertFalse(chat.friends.loaded)
        library.open("b_2")
        let shared = try XCTUnwrap(library.chat)
        XCTAssertFalse(shared.bot.canHaveFriends)
        let count = fixture.calls.count
        await shared.friends.refresh()
        await shared.friends.send(.invite("bot_invalid"))
        XCTAssertEqual(fixture.calls.count, count)
    }

    func testGmailConnectionChecksOnlyOwnershipAndAuthorizationWithoutReadingMessages() async throws {
        let fixture = Fixture()
        let api = fixture.makeAPI()
        let cases: [(Int, String, BotGmailConnection)] = [
            (200, "null", .disconnected),
            (403, "{}", .unknown),
            (404, "{}", .unavailable),
            (503, "{}", .unavailable),
            (200, #"{"connectedByCaller":false,"reauthorizationRequired":true,"mailbox":"hidden@example.com","agentEventsSince":"2026-12-01T03:00:00Z"}"#, .anotherOwner),
            (200, #"{"connectedByCaller":true,"reauthorizationRequired":true,"agentEventsSince":null}"#, .expired),
            (200, #"{"connectedByCaller":true,"reauthorizationRequired":false,"agentEventsSince":null}"#, .needsConsent),
            (200, #"{"connectedByCaller":true,"reauthorizationRequired":false,"mailbox":"hidden@example.com","agentEventsSince":"2026-12-01T03:00:00Z"}"#, .ready)
        ]
        for (code, payload, expected) in cases {
            fixture.onCall = { call in
                XCTAssertEqual(call.key, "GET v1/integrations/gmail-receive/connection")
                XCTAssertTrue(call.query.isEmpty && call.body.isEmpty)
                return (code, payload)
            }
            let state = try await api.gmailConnection()
            XCTAssertEqual(state, expected)
            XCTAssertFalse(state.label.contains("hidden"))
        }
        XCTAssertEqual(fixture.calls.count, cases.count)
    }

    func testSendOnlyGmailIsIndependentOfTheReceiveConnection() async throws {
        let fixture = Fixture()
        let api = fixture.makeAPI()
        fixture.onCall = { call in
            switch call.key {
            case "GET v1/integrations":
                return (200, #"{"integrations":[{"id":"out","provider":"gmail","name":"Gmail","is_enabled":true}]}"#)
            case "GET v1/integrations/connections": return (200, #"{"connections":[]}"#)
            case "GET v1/integrations/gmail-receive/connection":
                return (200, #"{"connectedByCaller":true,"reauthorizationRequired":false,"agentEventsSince":"2026-12-01T03:00:00Z"}"#)
            default: XCTFail("Unexpected endpoint \(call.key)"); return (404, "{}")
            }
        }
        let services = try await api.connections(.integrations)
        XCTAssertEqual(services.first?.name, "Gmail（送信専用）")
        XCTAssertEqual(services.first?.state, "未接続")
        XCTAssertEqual(fixture.calls.count, 2)
        let mail = try await api.gmailConnection()
        XCTAssertEqual(mail, .ready)
    }

    func testWorkspaceConnectionsAreReadOnlyAndSeparateFromBotGrants() async throws {
        let fixture = Fixture()
        let api = fixture.makeAPI()
        var allowed = true
        fixture.onCall = { call in
            XCTAssertEqual(call.method, "GET")
            XCTAssertTrue(call.body.isEmpty)
            switch call.path {
            case "v1/integrations":
                return (200, #"{"integrations":[{"id":"a","name":"Example","description":"test","is_enabled":true,"connection_method":"oauth"},{"id":"b","name":"Unconfigured","is_enabled":true,"requires_setup":true}]}"#)
            case "v1/integrations/connections":
                return allowed ? (200, #"{"connections":[{"integration_id":"a","provider":"example","status":"active","metadata":{"private":"hidden"}}]}"#) : (403, "{}")
            case "v1/integrations/providers":
                return (200, #"[{"key":"custom.xyz","name":"Beta","auth_methods":["api_key"],"connection":{"status":"error","settings":{"private":"hidden"}}},{"key":"custom.expired","name":"Expired","connection":{"status":"expired"}},{"key":"custom.paused","name":"Paused","connection":{"status":"paused"}}]"#)
            case "v1/ai/marketplace/items":
                return (200, """
                    {"items":[{"kind":"mcp_server","slug":"example","display_name":"Example","availability":"available",
                      "mcp_server":{"url":"https://other.invalid","auth":{"kind":"integration","provider":"example"}}},
                     {"kind":"plugin","slug":"docs","display_name":"Docs","availability":"available","installation":{}},
                     {"kind":"mcp_server","slug":"connected","display_name":"Tool","availability":"available",
                      "mcp_server":{"available_when_connected":true,"auth":{"kind":"integration","provider":"example"}}},
                     {"kind":"skill","slug":"extra","display_name":"Extra","availability":"coming_soon"}]}
                    """)
            default: XCTFail("Unexpected endpoint \(call.path)"); return (404, "{}")
            }
        }
        let integrations = try await api.connections(.integrations)
        XCTAssertEqual(integrations.first?.state, "接続済み")
        XCTAssertEqual(integrations.first?.detail, "test\nOAuth")
        XCTAssertEqual(integrations.last?.state, "初期設定が必要")
        let providers = try await api.connections(.providers)
        XCTAssertEqual(providers.first?.state, "再接続が必要")
        XCTAssertEqual(providers.first?.detail, "API キー")
        XCTAssertEqual(providers.first { $0.name == "Expired" }?.state, "再接続が必要")
        XCTAssertEqual(providers.first { $0.name == "Paused" }?.state, "一時停止中")
        let tools = try await api.connections(.marketplace)
        XCTAssertEqual(tools.first?.state, "導入済み")
        XCTAssertEqual(tools.first { $0.name == "Tool" }?.state, "連携で利用可能")
        XCTAssertEqual(tools.first { $0.name == "Extra" }?.state, "提供予定")
        XCTAssertEqual(tools.first { $0.name == "Example" }?.state, "未導入")
        XCTAssertFalse(String(describing: [integrations, providers, tools]).contains("hidden"))
        allowed = false
        let restricted = try await api.connections(.integrations)
        XCTAssertEqual(restricted.first?.state, "状態不明")
        let console = try XCTUnwrap(BotConsole(endpoint: URL(string:"https://api.n1.tachy.one")!, tenant:"tn_example"))
        XCTAssertEqual(console.url(for: .marketplace).absoluteString,
                       "https://platform-ui.txcloud.app/ai/marketplace?tenant=tn_example")
        XCTAssertNil(BotConsole(endpoint: URL(string:"https://other.invalid")!, tenant:"tn_example"))
        XCTAssertNil(BotConsole(endpoint: console.base, tenant:"tn_example&other=true"))
    }

    func testMailAccessDistinguishesOldServersFromAnExplicitChoice() async throws {
        let fixture = Fixture()
        let api = fixture.makeAPI()
        let old = try await api.triggers("b_1")
        XCTAssertEqual(old.mailAllowed, .unsupported)
        do {
            _ = try await api.change("b_1", .mailAccess(false))
            XCTFail("An old server cannot confirm that all reads were blocked")
        } catch {}
        fixture.onCall = { call in
            let answer = (call.body["mail_allowed"] as? Bool).map(String.init) ?? "null"
            return (200, Fixture.activity.replacingOccurrences(of: "{", with: "{\"mail_allowed\":\(answer),"))
        }
        let inherited = try await api.triggers("b_1")
        XCTAssertEqual(inherited.mailAllowed, .inherited)
        for allowed in [false, true] {
            let result = try await api.change("b_1", .mailAccess(allowed))
            XCTAssertEqual(result.mailAllowed, allowed ? .allowed : .blocked)
            XCTAssertEqual(result.canCheckMail, allowed)
            XCTAssertFalse(result.mailEnabled)
            XCTAssertEqual(fixture.calls.last?.body as? [String: Bool], ["mail_allowed": allowed])
        }
    }

    func testLateListCannotUndoACreation() async throws {
        let fixture = Fixture()
        var release: CheckedContinuation<Void, Never>?
        fixture.onCall = { call in
            guard call.key == "GET v1/ai/bots" else { return nil }
            await withCheckedContinuation { release = $0 }
            return (200, #"{"bots":[]}"#)
        }
        let library = BotLibrary(api: fixture.makeAPI())
        let oldList = Task { await library.refresh() }
        while release == nil { await Task.yield() }
        try await library.save(BotDraft(), editing: nil)
        release?.resume()
        await oldList.value
        XCTAssertTrue(library.loaded)
        XCTAssertEqual(library.chat?.bot.id, "b_1")
    }

    func testDevelopmentShowsItsStateAndThePullRequestTheAgentMade() async throws {
        let fixture = Fixture()
        var running = true
        fixture.onCall = { call in
            switch call.key {
            case "GET v1/ai/bots/b_1/work":
                return (200, """
                    {"available":true,"work":[
                     {"id":"w1","title":"見出しを直す","goal":"g","done_when":"d","repository":"acme/app",
                      "mac":"Mac mini","created_at":"2027-01-01T00:00:00Z",
                      "runs":[{"status":"started","coding_job_id":"J1","created_at":"2027-01-01T00:00:00Z"}]},
                     {"id":"w2","title":"失敗","runs":[{"status":"started","coding_job_id":"J2"}]},
                     {"id":"w3","title":"他の人","runs":[{"status":"started","coding_job_id":"J3"}]},
                     {"id":"w4","title":"未開始","runs":[{"status":"failed","coding_job_id":null}]}]}
                    """)
            case "GET v1/agent/coding-jobs/J1":
                return (200, running ? #"{"job":{"status":"running","normalized_output":null}}"# : """
                    {"job":{"status":"succeeded","normalized_output":{"format":"json","body":
                     {"pr_url":"https://github.com/acme/app/pull/12","submission":{"status":"submitted"}}}}}
                    """)
            case "GET v1/agent/coding-jobs/J2":
                return (200, """
                    {"job":{"status":"succeeded","normalized_output":{"format":"json","body":
                     {"pr_url":"https://github.com.example/acme/app/pull/12","submission":{"status":"failed"}}}}}
                    """)
            case "GET v1/agent/coding-jobs/J3": return (403, "{}")
            default: return nil
            }
        }
        let list = BotDevelopments(api: fixture.makeAPI(), botID: "b_1")
        await list.refresh()
        XCTAssertEqual(list.items.map { list.label($0) }, ["実行中", "PRを作れませんでした", "状態を見る権限がありません", "開始できませんでした"])
        XCTAssertEqual(list.items[0].place, "app · Mac mini で実行")
        XCTAssertEqual(list.active, 1)
        XCTAssertEqual(list.items.compactMap { list.pullRequest($0) }, [])

        running = false
        fixture.calls = []
        await list.refresh()
        XCTAssertEqual(list.label(list.items[0]), "作業完了")
        XCTAssertEqual(list.pullRequest(list.items[0])?.absoluteString, "https://github.com/acme/app/pull/12")
        XCTAssertEqual(list.active, 0)
        // Ended work is not asked about again, and nothing is ever written.
        XCTAssertEqual(fixture.calls.map(\.key), ["GET v1/ai/bots/b_1/work", "GET v1/agent/coding-jobs/J1"])
    }

    func testDevelopmentStaysHiddenWhereTheServerDoesNotOfferIt() async throws {
        let fixture = Fixture()
        fixture.onCall = { _ in (404, "{}") }
        let old = BotDevelopments(api: fixture.makeAPI(), botID: "b_1")
        await old.refresh()
        XCTAssertTrue(old.unavailable)
        XCTAssertTrue(old.items.isEmpty)
        fixture.onCall = { _ in (200, #"{"available":false,"work":[]}"#) }
        let closed = BotDevelopments(api: fixture.makeAPI(), botID: "b_1")
        await closed.refresh()
        XCTAssertTrue(closed.unavailable)
        fixture.onCall = { _ in (503, "{}") }
        let broken = BotDevelopments(api: fixture.makeAPI(), botID: "b_1")
        await broken.refresh()
        XCTAssertFalse(broken.unavailable)
    }
}
