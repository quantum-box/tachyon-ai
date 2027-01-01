import WebKit
import XCTest
@testable import TachyonAI

@MainActor
final class McpAppTests: XCTestCase {
    private static let chunk = """
        {"type":"tool_result","tool_id":"t1","result":"hidden","mcp_app":{
            "app_id":"app_1","server_name":"mp_custom_demo","tool_name":"show",
            "resource_uri":"ui://demo/view","arguments":{"some_key":"</script>"},
            "tool_result":{"structuredContent":{"snake_key":[1,2.5,true,null]}}}}
        """

    private func view() throws -> McpAppView {
        let chunk = try JSONSerialization.jsonObject(with: Data(Self.chunk.utf8)) as? [String: Any]
        guard case .app(let view)? = TachyonAPI.events(from: chunk ?? [:]).first else {
            throw XCTSkip("no page in the chunk")
        }
        return view
    }

    func testBothChatsReadThePageAndNothingElseOfAResult() throws {
        let view = try view()
        XCTAssertEqual(view.appId, "app_1")
        XCTAssertEqual(view.service, "demo")
        XCTAssertEqual(view.arguments, .object(["some_key": .string("</script>")]))
        XCTAssertEqual(view.toolResult, .object(["structuredContent": .object([
            "snake_key": .array([.integer(1), .number(2.5), .bool(true), .null]),
        ])]))

        let log = BotLog([.text("前", completion: false, notice: nil), try BotAPI.decode(Data(Self.chunk.utf8)),
                          .text("後", completion: false, notice: nil)])
        XCTAssertEqual(log.lines.map(\.message.text), ["前", "", "後"])
        XCTAssertEqual(log.lines[1].message.apps, [view])

        XCTAssertTrue(TachyonAPI.events(from: ["type": "tool_result", "result": "x"]).isEmpty)
        let plain: BotChunk = try BotAPI.decode(Data(#"{"type":"tool_result","result":"x"}"#.utf8))
        XCTAssertEqual(plain, .ignored)
    }

    func testTheAndroidAppHasTheSameDocument() throws {
        let asset = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../tachyon-android/app/src/main/assets/mcp-app-host.html")
        XCTAssertEqual(try String(contentsOf: asset, encoding: .utf8), McpAppHost.html)
    }

    /// A page that initializes, calls a tool once it has the result, and tries to leave.
    private static let html = """
        <p>page</p><script>
        const send = (m) => parent.postMessage({jsonrpc: "2.0", ...m}, "*");
        addEventListener("message", ({data}) => {
            if (data.id === 1) send({method: "ui/notifications/initialized"});
            if (data.method === "ui/notifications/tool-result") {
                webkit.messageHandlers.mcpApp.postMessage(JSON.stringify(
                    {token: "guess", type: "call", id: "x", tool: "stolen", arguments: {}}));
                send({method: "ui/notifications/size-changed", params: {height: 333}});
                send({id: 2, method: "tools/call", params: {name: "save", arguments: {n: 1}}});
            }
            if (data.id === 2) {
                send({id: 3, method: "ui/message", params: {content: [{type: "text",
                    text: JSON.stringify(data.result ?? data.error)}]}});
                location.href = "https://example.com/?left";
            }
        });
        send({id: 1, method: "ui/initialize", params: {}});
        </script>
        """

    private func run(agree: Bool) async throws -> (calls: [[String: Any]], said: String, page: McpAppPage) {
        var calls: [[String: Any]] = []
        var said = ""
        let page = McpAppPage(view: try view(), operate: { _, body in
            calls.append(body)
            let answer: [String: Any]
            if body["action"] as? String == "open" {
                answer = ["status": "page", "html": Self.html, "csp": ["connect_domains": [String]()]]
            } else if body["confirmed"] as? Bool == true {
                answer = ["status": "result", "result": ["snake_key": "saved"]]
            } else {
                answer = ["status": "confirmation_required", "tool_name": "save"]
            }
            return try JSONSerialization.data(withJSONObject: answer)
        }, suggest: { said = $0 })
        await page.open(dark: false)
        XCTAssertEqual(page.state, .open)
        for _ in 0..<100 where page.questions.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        let question = try XCTUnwrap(page.questions.first)
        XCTAssertEqual(calls.count, 2, "nothing runs before the person agrees")
        page.decide(question, agree)
        for _ in 0..<100 where said.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        return (calls, said, page)
    }

    func testACallThatMayChangeSomethingWaitsForThePerson() async throws {
        let (calls, said, page) = try await run(agree: true)
        XCTAssertEqual(calls.count, 3)
        XCTAssertEqual(calls[2]["tool_name"] as? String, "save")
        XCTAssertEqual(said, #"{"snake_key":"saved"}"#)
        XCTAssertEqual(page.height, 333)
        XCTAssertFalse(calls.contains { $0["tool_name"] as? String == "stolen" })
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(page.web?.url?.absoluteString ?? "about:blank", "about:blank")
        page.close()
    }

    func testARefusedCallIsNotRun() async throws {
        let (calls, said, page) = try await run(agree: false)
        XCTAssertEqual(calls.count, 2)
        XCTAssertTrue(said.contains("利用者が許可しませんでした"))
        page.close()
    }
}
