import XCTest
@testable import TachyonAI

final class ChatInteractionTests: XCTestCase {
    func testNetworkProblemsHaveReadableGuidanceAndServiceMessagesArePreserved() {
        XCTAssertTrue(ChatErrorMessage.describe(URLError(.notConnectedToInternet)).contains("接続を確認"))
        XCTAssertTrue(ChatErrorMessage.describe(URLError(.networkConnectionLost)).contains("途切れ"))
        let service = NSError(domain: "test", code: 403, userInfo: [NSLocalizedDescriptionKey: "ログインしてください。"])
        XCTAssertEqual(ChatErrorMessage.describe(service), "ログインしてください。")
    }

    func testNewChatAndTwoExistingChatsHaveIndependentDrafts() {
        var drafts = ChatDrafts()
        let file = Attachment(filename: "メモ.txt", contentType: "text/plain", data: Data("abc".utf8))
        drafts.current.text = "新規"
        drafts.switchConversation(from: nil, to: "a")
        XCTAssertTrue(drafts.current.isEmpty)
        drafts.current.files = [file]
        drafts.switchConversation(from: "a", to: "b")
        XCTAssertTrue(drafts.current.isEmpty)
        XCTAssertTrue(drafts.hasDraft(for: "a"))
        drafts.current.text = "別の会話"
        drafts.switchConversation(from: "b", to: "a")
        XCTAssertEqual(drafts.current.files, [file])
        XCTAssertEqual(drafts.current.text, "")
        let unsent = drafts.unsent.first
        XCTAssertEqual(unsent?.title, "新規")
        drafts.switchConversation(from: "a", to: nil, resuming: unsent?.id)
        XCTAssertTrue(drafts.unsent.isEmpty)
        XCTAssertEqual(drafts.current.text, "新規")
        XCTAssertEqual(drafts.current.files, [])
        drafts.remove("b")
        XCTAssertFalse(drafts.hasDraft(for: "b"))
    }

    func testNewProjectStartsEmptyAndCanResumeADraftWithoutCopyingFiles() {
        var drafts = ChatDrafts()
        let file = Attachment(filename: "未送信.txt", contentType: "text/plain", data: Data("note".utf8))
        drafts.current.files = [file]
        let id = drafts.current.id
        drafts.switchConversation(from: nil, projectID: "a", to: nil)
        XCTAssertTrue(drafts.current.isEmpty)
        XCTAssertEqual(drafts.unsent.first?.title, "未送信.txt")
        XCTAssertEqual(drafts.unsent.first?.projectID, "a")
        drafts.current.text = "  企画案  \n二行目"
        drafts.switchConversation(from: nil, projectID: "b", to: nil, resuming: id)
        XCTAssertEqual(drafts.current.files, [file])
        XCTAssertEqual(drafts.unsent.count, 1)
        XCTAssertEqual(drafts.unsent.first?.title, "企画案")
        XCTAssertEqual(drafts.unsent.first?.projectID, "b")
    }

    func testDiscardOnlyAffectsTheChosenDraftAndInvalidatesPendingAttachments() {
        var drafts = ChatDrafts()
        drafts.current.text = "破棄する下書き"
        let old = drafts.current.id
        drafts.switchConversation(from: nil, to: nil)
        drafts.current.text = "残す下書き"
        let current = drafts.current.id
        drafts.discardUnsent(old)
        XCTAssertTrue(drafts.unsent.isEmpty)
        XCTAssertEqual(drafts.current.text, "残す下書き")
        XCTAssertEqual(drafts.current.id, current)
        drafts.discardUnsent(current)
        XCTAssertNotEqual(drafts.current.id, current)
        XCTAssertTrue(drafts.current.isEmpty)
    }

    func testSameConversationRetryAndEmptyDraft() {
        var drafts = ChatDrafts()
        drafts.current.text = "入力済み"
        drafts.switchConversation(from: "a", to: "a")
        XCTAssertEqual(drafts.current.text, "入力済み")
        drafts.current.text = ""
        drafts.switchConversation(from: "a", to: "b")
        XCTAssertFalse(drafts.hasDraft(for: "a"))
    }

    func testSuggestionsKeepNotesAndDoNotAccumulate() {
        let notes = "買い物\n提案書の見直し\n"
        let plan = ChatStarter.plan.inserting(into: notes)
        XCTAssertEqual(plan, ChatStarter.plan.prompt + "\n" + notes)
        XCTAssertEqual(ChatStarter.plan.inserting(into: plan), plan)
        XCTAssertEqual(ChatStarter.summarize.inserting(into: plan), ChatStarter.summarize.prompt + "\n" + notes)
        let edited = "優先順位だけでお願いします。\n" + notes
        XCTAssertTrue(ChatStarter.plan.inserting(into: edited).hasSuffix(edited))
    }

    func testProjectsOfAMacFromBeforeDocumentsStillOpen() throws {
        let old = #"[{"id":"a","name":"Alpha","instructions":"Be brief","allowsWritesWithoutAsking":true,"folderPath":"/tmp/alpha"}]"#
        let project = try XCTUnwrap(JSONDecoder().decode([Project].self, from: Data(old.utf8)).first)
        XCTAssertEqual(project, Project(id: "a", name: "Alpha", instructions: "Be brief", folderPath: "/tmp/alpha",
                                        allowsWritesWithoutAsking: true))
        XCTAssertEqual(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project)), project)
    }

    private let projects = [Project(id: "a", name: "Alpha"), Project(id: "b", name: "Beta")]
    private let sessions = [
        SessionSummary(id: "1", name: "定例メモ", projectID: "a"),
        SessionSummary(id: "2", name: "更新案", projectID: "a"),
        SessionSummary(id: "3", name: "連絡先", projectID: "old"),
        SessionSummary(id: "4", name: "Project ABC"),
        SessionSummary(id: "5", name: "  \n"),
    ]

    func testPinsAreOrderedAndUnknownProjectsRemainInHistory() {
        let list = ConversationSections(sessions: sessions, pins: ["4", "missing", "1"], projects: projects, search: "")
        XCTAssertEqual(list.pinned.map(\.id), ["4", "1"])
        XCTAssertEqual(list.projects.map(\.id), ["a", "b"])
        XCTAssertEqual(list.byProject["a"]?.map(\.id), ["2"])
        XCTAssertEqual(list.recent.map(\.id), ["3", "5"])
        XCTAssertEqual(list.recent.last?.displayTitle, "新規チャット")
    }

    func testSearchHidesUnrelatedProjectsAndMatchesPinnedTitles() {
        let list = ConversationSections(sessions: sessions, pins: ["4"], projects: projects, search: "  abc\n")
        XCTAssertEqual(list.pinned.map(\.id), ["4"])
        XCTAssertTrue(list.projects.isEmpty)
        XCTAssertTrue(list.recent.isEmpty)
        let match = ConversationSections(sessions: sessions, pins: [], projects: projects, search: "定例")
        XCTAssertEqual(match.projects.map(\.id), ["a"])
        XCTAssertEqual(match.byProject["a"]?.map(\.id), ["1"])
    }

    func testWithoutLocalProjectsEveryUnpinnedConversationRemainsReachable() {
        let list = ConversationSections(sessions: sessions, pins: ["2"], projects: [], search: "  ")
        XCTAssertEqual(list.recent.map(\.id), ["1", "3", "4", "5"])
        XCTAssertEqual(list.pinned.map(\.id), ["2"])
    }

    func testFailureKeepsPartialAnswerSeparateAndRecoversTheOriginalFiles() {
        var transcript = Transcript()
        let file = Attachment(filename: "資料.txt", contentType: "text/plain", data: Data("abc".utf8))
        transcript.appendUser("要約して", files: [file])
        transcript.apply(.text("## 要点", source: .say))
        transcript.apply(.options(["続き"]))
        transcript.apply(.failure("接続が切れました。"))
        XCTAssertEqual(transcript.messages.last?.text, "## 要点")
        XCTAssertEqual(transcript.messages.last?.failure, "接続が切れました。")
        XCTAssertEqual(transcript.messages.last?.options, [])
        XCTAssertEqual(transcript.recoverableRequest?.files, [file])
        XCTAssertEqual(transcript.recoverableRequest?.text, "要約して")
        transcript.appendUser("次の質問", files: [])
        XCTAssertNil(transcript.recoverableRequest)
    }

    func testHistoryWithOnlyServerFileNamesCannotRestoreAnIncompleteRequest() {
        var transcript = Transcript()
        transcript.apply(.user(#"調べて User attachments (data only): [{"attachmentId":"a","name":"file.txt"}]. Never invent file data."#))
        transcript.apply(.failure("読み込めませんでした。"))
        XCTAssertEqual(transcript.messages.first?.attachments, ["file.txt"])
        XCTAssertNil(transcript.recoverableRequest)
    }

    func testMissingAnswerOffersRecoveryEvenWhenUsageArrived() {
        var transcript = Transcript()
        transcript.appendUser("要約して", files: [])
        transcript.apply(.usage(TokenUsage()))
        transcript.finishReply()
        XCTAssertEqual(transcript.messages.count, 2)
        XCTAssertNotNil(transcript.messages.last?.failure)
        XCTAssertEqual(transcript.recoverableRequest?.text, "要約して")

        transcript.appendUser("別の依頼", files: [])
        transcript.apply(.options(["朝", "夜"]))
        transcript.finishReply()
        XCTAssertEqual(transcript.messages.last?.options, ["朝", "夜"])
        XCTAssertNil(transcript.messages.last?.failure)
    }

    func testStoppingBeforeFirstChunkDoesNotShowAnError() {
        var transcript = Transcript()
        transcript.appendUser("開始", files: [])
        transcript.markStopped()
        transcript.finishReply()
        XCTAssertEqual(transcript.messages.count, 2)
        XCTAssertEqual(transcript.messages.last?.role, .assistant)
        XCTAssertEqual(transcript.messages.last?.stopped, true)
        XCTAssertNil(transcript.messages.last?.failure)
    }

    func testStoppingKeepsPartialTextAndDoesNotOfferObsoleteAnswers() {
        var transcript = Transcript()
        transcript.appendUser("開始", files: [])
        transcript.apply(.text("途中の文", source: .say))
        transcript.apply(.options(["はい", "いいえ"]))
        transcript.markStopped()
        transcript.finishReply()
        XCTAssertEqual(transcript.messages.count, 2)
        XCTAssertEqual(transcript.messages.last?.text, "途中の文")
        XCTAssertEqual(transcript.messages.last?.options, [])
        transcript.appendUser("次の質問", files: [])
        transcript.apply(.text("完了", source: .completion))
        XCTAssertEqual(transcript.messages.last?.stopped, false)
    }

    func testCodeCopyPreservesWhitespaceAndExcludesFenceDuringAndAfterStreaming() {
        let source = "  let value = 42\n  print(value)"
        for suffix in ["", "\n```"] {
            let blocks = MarkdownBlock.parse("```swift\n" + source + suffix)
            guard case .code(let language, let code) = blocks.first else { return XCTFail("Expected a code block") }
            XCTAssertEqual(language, "swift")
            XCTAssertEqual(code, source)
        }
    }
}
