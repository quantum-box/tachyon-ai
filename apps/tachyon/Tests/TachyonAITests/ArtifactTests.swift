import XCTest
@testable import TachyonAI

@MainActor
final class ArtifactTests: XCTestCase {
    private let page = "<!doctype html><p id=a>1</p><p id=b>1</p>"

    private func reference(_ outcome: ArtifactLibrary.Outcome) throws -> ArtifactReference {
        guard case .changed(let reference) = outcome else { XCTFail("\(outcome)"); throw CancellationError() }
        return reference
    }

    /// What the server sends for a client tool call, live and in the history.
    private func call(_ name: String, _ args: [String: Any]) -> [String: Any] {
        ["type": "tool_call_pending", "tool_id": UUID().uuidString, "tool_name": name, "args": args]
    }

    func testAConversationReplayedFromHistoryHasTheSameVersions() throws {
        let chunks: [[String: Any]] = [
            ["type": "user", "text": "計算する画面を作って"],
            call("artifact_create", ["title": "計算", "html": page]),
            call("artifact_update", ["id": "a1", "edits": [["old": "id=a>1", "new": "id=a>2"]]]),
            call("artifact_update", ["id": "a1", "edits": [["old": "nowhere", "new": "x"]]]),
            call("artifact_read", ["id": "a1"]),
            call("artifact_update", ["id": "a1", "edits": [["old": "id=b>1", "new": "id=b>3"]], "title": "計算2"]),
            call("artifact_update", ["id": "a1", "edits": [["old": "id=b>3", "new": "id=b>4"]]]),
            ["type": "say", "text": "できたよ"],
            ["type": "user", "text": "最初に戻して"],
            call("artifact_update", ["id": "a1", "restore_version": 1]),
        ]
        func replay() throws -> Transcript {
            // Through JSON, as they arrive.
            let data = try JSONSerialization.data(withJSONObject: chunks)
            let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
            var transcript = Transcript()
            decoded.flatMap(TachyonAPI.events).forEach { transcript.apply($0) }
            return transcript
        }
        let first = try replay()
        let artifact = try XCTUnwrap(first.artifacts["a1"])
        XCTAssertEqual(artifact.versions.map(\.number), [1, 2, 3, 4, 5])
        XCTAssertEqual(artifact.versions.map(\.title), ["計算", "計算", "計算2", "計算2", "計算"])
        XCTAssertEqual(artifact.versions[3].html, "<!doctype html><p id=a>2</p><p id=b>4</p>")
        XCTAssertEqual(artifact.latest.html, page)
        XCTAssertEqual(artifact.latest.restoredFrom, 1)
        // One entry per artifact in a reply, for its last version.
        XCTAssertEqual(first.messages.map { $0.artifacts.map(\.version) }, [[], [4], [], [5]])
        XCTAssertEqual(try replay().artifacts["a1"], artifact)
    }

    func testAnUpdateAppliesCompletelyOrNotAtAll() throws {
        var library = ArtifactLibrary()
        _ = library.run(ArtifactTools.create, args: ["title": "x", "html": page])
        let rejected: [[String: Any]] = [
            ["id": "a1", "edits": [["old": "id=a>1", "new": "id=a>2"], ["old": "missing", "new": ""]]],
            ["id": "a1", "edits": [["old": "<p", "new": "<b"]]],
            ["id": "a1", "edits": [["old": "", "new": "x"]]],
            ["id": "a1", "edits": [["old": page, "new": " "]]],
            ["id": "a1", "edits": [["old": "id=a", "new": "id=c"]], "restore_version": 1],
            ["id": "a1", "restore_version": 9],
            ["id": "a1"],
            ["id": "a2", "title": "y"],
        ]
        for args in rejected {
            guard case .failed = library.run(ArtifactTools.update, args: args) else {
                return XCTFail("Accepted \(args)")
            }
        }
        XCTAssertEqual(library["a1"]?.versions.count, 1)
        XCTAssertEqual(library["a1"]?.latest.html, page)
        guard case .failed = library.run(ArtifactTools.create, args: ["title": "x", "html": " \n"]) else {
            return XCTFail("Accepted an empty page")
        }
        XCTAssertEqual(library.artifacts.count, 1)
    }

    /// A Japanese page in decomposed form looks the same but is other text.
    func testEditsMatchTheExactText() {
        var library = ArtifactLibrary()
        _ = library.run(ArtifactTools.create, args: ["title": "x", "html": "<p>か\u{3099}</p>"])
        guard case .failed = library.run(
            ArtifactTools.update, args: ["id": "a1", "edits": [["old": "\u{304C}", "new": "x"]]]) else {
            return XCTFail("Matched text that only looks the same")
        }
    }

    func testAReplyThatOnlyMadeAPageIsAnAnswer() {
        var transcript = Transcript()
        transcript.appendUser("作って", files: [])
        transcript.runArtifactTool(ArtifactTools.create, args: ["title": "x", "html": page])
        transcript.finishReply()
        XCTAssertNil(transcript.messages.last?.failure)
    }

    /// The way the agent works: a broken page reports what is wrong, and the fixed one is clean.
    func testABrokenPageReportsItsProblemAndTheFixedVersionIsClean() async throws {
        let pane = BrowserPaneModel()
        let shownBefore = pane.isShown
        defer { pane.isShown = shownBefore }
        var library = ArtifactLibrary()
        let broken = try reference(library.run(ArtifactTools.create, args: [
            "title": "合計", "html": "<!doctype html><p id=o></p><script>o.textContent = totl(1, 2)</script>",
        ]))
        let problems = await pane.open(try XCTUnwrap(library["a1"]), version: broken.version)
        let answer = ArtifactTools.result(broken, problems: problems)
        XCTAssertTrue(answer.contains("totl"), answer)

        let fixed = try reference(library.run(ArtifactTools.update, args: [
            "id": "a1", "edits": [["old": "totl(1, 2)", "new": "1 + 2"]],
        ]))
        let remaining = await pane.open(try XCTUnwrap(library["a1"]), version: fixed.version)
        XCTAssertEqual(remaining, [])
        XCTAssertEqual(pane.tabs.count, 1, "Each artifact keeps one tab")
        guard case .artifact(let tab)? = pane.selectedTab?.content else { return XCTFail("No artifact tab") }
        XCTAssertEqual(tab.shown.number, 2)
        let text = try await tab.sandbox?.page.callJavaScript("return o.textContent")
        XCTAssertEqual(text as? String, "3")

        // Looking at an earlier version changes nothing about the artifact.
        await pane.open(tab.artifact, version: 1)
        XCTAssertEqual(tab.shown.number, 1)
        XCTAssertEqual(tab.artifact.latest.number, 2)
    }
}
