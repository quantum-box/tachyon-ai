import Foundation
import Observation
import WebKit

/// Any JSON. Keys keep their spelling, whatever the decoder does to the fields around it.
indirect enum McpJSON: Codable, Equatable {
    case null, bool(Bool), integer(Int64), number(Double), string(String), array([McpJSON]), object([String: McpJSON])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let value = try? c.decode(Bool.self) { self = .bool(value) }
        else if let value = try? c.decode(Int64.self) { self = .integer(value) }
        else if let value = try? c.decode(Double.self) { self = .number(value) }
        else if let value = try? c.decode(String.self) { self = .string(value) }
        else if let value = try? c.decode([McpJSON].self) { self = .array(value) }
        else { self = .object(try c.decode([String: McpJSON].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let value): try c.encode(value)
        case .integer(let value): try c.encode(value)
        case .number(let value): try c.encode(value)
        case .string(let value): try c.encode(value)
        case .array(let value): try c.encode(value)
        case .object(let value): try c.encode(value)
        }
    }
}

/// The page (MCP App) a connected service offers for one tool result.
struct McpAppView: Decodable, Equatable, Identifiable {
    let appId: String
    let serverName: String
    /// A Mac keeps these two and sends them with the page.
    var arguments = McpJSON.object([:])
    var toolResult = McpJSON.object([:])
    var id: String { appId }

    /// The name without the prefix a run gives it.
    var service: String {
        var name = serverName[...]
        for prefix in ["mp_", "custom_"] where name.hasPrefix(prefix) { name = name.dropFirst(prefix.count) }
        return String(name)
    }

    @MainActor
    static func read(_ value: Any?) -> McpAppView? {
        guard let value = value as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
        return try? BotAPI.decode(data)
    }
}

/// Asks the server of one shown page: the app's id and the request, answered with JSON.
typealias McpAppOperation = @MainActor (String, [String: Any]) async throws -> Data

/// The pages of one conversation. They outlive their rows, which a long transcript drops
/// while they are out of sight.
@MainActor
@Observable
final class McpApps {
    private let operate: McpAppOperation
    private let suggest: (String) -> Void
    @ObservationIgnored private var pages: [String: McpAppPage] = [:]

    /// `suggest` gets text a page wants to send. The person sends it.
    init(operate: @escaping McpAppOperation, suggest: @escaping (String) -> Void) {
        self.operate = operate
        self.suggest = suggest
    }

    func page(_ view: McpAppView) -> McpAppPage {
        if let page = pages[view.appId] { return page }
        let page = McpAppPage(view: view, operate: operate, suggest: suggest)
        pages[view.appId] = page
        return page
    }

    func clear() {
        pages.values.forEach { $0.close() }
        pages = [:]
    }
}

/// One page and what it asks for.
///
/// The page is someone else's code. `McpAppHost` runs it in a frame without an origin and
/// under a policy; this class is the only way from there to the server. What may change
/// something, and every link, waits for the person.
@MainActor
@Observable
final class McpAppPage {
    struct Question: Identifiable {
        let id = UUID()
        let text: String
        let accept: String
        fileprivate let answer: CheckedContinuation<Bool, Never>
    }

    struct Refusal: LocalizedError {
        var errorDescription: String? = "利用者が許可しませんでした"
    }

    enum State: Equatable {
        case closed, opening, open, failed(String)
    }

    let view: McpAppView
    private(set) var state = State.closed
    private(set) var height: CGFloat = 160
    private(set) var bordered = true
    private(set) var questions: [Question] = []
    private(set) var web: WKWebView?
    var openLink: (URL) -> Void = { _ in }

    @ObservationIgnored private let operate: McpAppOperation
    @ObservationIgnored private let suggest: (String) -> Void
    @ObservationIgnored private let token = UUID().uuidString
    @ObservationIgnored private var guardian: McpAppGuardian?
    @ObservationIgnored private var dark = false

    init(view: McpAppView, operate: @escaping McpAppOperation, suggest: @escaping (String) -> Void) {
        self.view = view
        self.operate = operate
        self.suggest = suggest
    }

    func open(dark: Bool) async {
        guard state != .opening, state != .open else { return }
        state = .opening
        self.dark = dark
        do {
            let answer: Answer = try BotAPI.decode(await operate(view.appId, ["action": "open"]))
            guard state == .opening else { return }
            guard answer.status == "page", let html = answer.html else { throw TachyonAPI.APIError.badResponse }
            bordered = answer.prefersBorder ?? true
            let guardian = McpAppGuardian { [weak self] in self?.receive($0) }
            self.guardian = guardian
            let web = guardian.webView()
            web.loadHTMLString(try document(html: html, csp: answer.csp, arguments: answer.arguments, result: answer.toolResult), baseURL: nil)
            self.web = web
            state = .open
        } catch {
            guard state == .opening else { return }
            if case TachyonAPI.APIError.http(404, _, _) = error {
                state = .failed("この画面は今は開けません。接続が外れたか、機能がオフです。")
            } else {
                state = .failed("画面を開けませんでした。")
            }
        }
    }

    func close() {
        web?.stopLoading()
        web?.configuration.userContentController.removeAllScriptMessageHandlers()
        web = nil
        guardian = nil
        state = .closed
        let waiting = questions
        questions = []
        waiting.forEach { $0.answer.resume(returning: false) }
    }

    func decide(_ question: Question, _ agreed: Bool) {
        guard let index = questions.firstIndex(where: { $0.id == question.id }) else { return }
        questions.remove(at: index).answer.resume(returning: agreed)
    }

    func show(dark: Bool) {
        guard self.dark != dark else { return }
        self.dark = dark
        tell(["theme": dark ? "dark" : "light", "variables": Self.variables(dark: dark)])
    }

    // MARK: - The page's document

    private struct Answer: Decodable {
        let status: String
        let html: String?
        let csp: [String: McpJSON]?
        let prefersBorder: Bool?
        let result: McpJSON?
        let arguments, toolResult: McpJSON?
    }

    private struct Config: Encodable {
        let token, html: String
        let csp: [String: McpJSON]
        let arguments, result: McpJSON
        let theme, platform, locale, timeZone: String
        let variables: [String: String]
    }

    func document(html: String, csp: [String: McpJSON]?, arguments: McpJSON? = nil,
                  result: McpJSON? = nil) throws -> String {
        #if os(macOS)
        let platform = "desktop"
        #else
        let platform = "mobile"
        #endif
        let data = try JSONEncoder().encode(Config(
            token: token, html: html, csp: csp ?? [:], arguments: arguments ?? view.arguments,
            result: result ?? view.toolResult,
            theme: dark ? "dark" : "light", platform: platform, locale: Locale.current.identifier(.bcp47),
            timeZone: TimeZone.current.identifier, variables: Self.variables(dark: dark)))
        // Nothing in the data can end the script it stands in.
        let json = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "<", with: "\\u003c")
        return McpAppHost.html.replacingOccurrences(of: McpAppHost.placeholder, with: json)
    }

    private static func variables(dark: Bool) -> [String: String] {
        ["--color-background-primary": dark ? "#1c1c1e" : "#ffffff",
         "--color-background-secondary": dark ? "#2c2c2e" : "#f2f2f7",
         "--color-text-primary": dark ? "#ffffff" : "#1c1c1e",
         "--color-text-secondary": dark ? "#aeaeb2" : "#636366",
         "--color-border-primary": dark ? "#3a3a3c" : "#d1d1d6",
         "--font-sans": "-apple-system, system-ui, sans-serif"]
    }

    // MARK: - What the page asks for

    /// A message of the host document. The page's own frame can post here too, but it
    /// does not know the token.
    func receive(_ message: String) {
        guard let asked = try? JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any],
              asked["token"] as? String == token else { return }
        if asked["type"] as? String == "size" {
            if let wanted = asked["height"] as? Double { height = min(720, max(40, wanted)) }
            return
        }
        guard let id = asked["id"] as? String else { return }
        Task {
            do {
                let result = try await answer(asked)
                tell(["id": id, "result": result])
            } catch {
                tell(["id": id, "error": error.localizedDescription])
            }
        }
    }

    private func answer(_ asked: [String: Any]) async throws -> Any {
        switch asked["type"] as? String {
        case "call":
            guard let tool = asked["tool"] as? String else { throw TachyonAPI.APIError.badResponse }
            var call: [String: Any] = [
                "action": "call", "tool_name": tool, "arguments": asked["arguments"] ?? [String: Any](),
            ]
            let first = try result(await operate(view.appId, call))
            if let first { return first }
            guard await ask("\(view.service) で「\(tool)」を実行しますか？ 内容が変わることがあります。", accept: "実行する")
            else { throw Refusal() }
            call["confirmed"] = true
            guard let done = try result(await operate(view.appId, call)) else { throw TachyonAPI.APIError.badResponse }
            return done
        case "read":
            guard let uri = asked["uri"] as? String,
                  let read = try result(await operate(view.appId, ["action": "read", "uri": uri]))
            else { throw TachyonAPI.APIError.badResponse }
            return read
        case "link":
            guard let text = asked["url"] as? String, let url = URL(string: text), url.scheme == "https",
                  await ask("\(url.absoluteString) を開きますか？", accept: "開く") else { throw Refusal() }
            openLink(url)
            return [String: Any]()
        case "message":
            suggest(asked["text"] as? String ?? "")
            return [String: Any]()
        default:
            throw TachyonAPI.APIError.badResponse
        }
    }

    /// The result of a call or a read; nil when the person has to agree first.
    private func result(_ data: Data) throws -> Any? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TachyonAPI.APIError.badResponse
        }
        return json["status"] as? String == "result" ? json["result"] ?? [String: Any]() : nil
    }

    private func ask(_ text: String, accept: String) async -> Bool {
        guard state == .open else { return false }
        return await withCheckedContinuation { questions.append(Question(text: text, accept: accept, answer: $0)) }
    }

    private func tell(_ message: [String: Any]) {
        guard let web, let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        web.callAsyncJavaScript(
            "window.mcpAppReceive(JSON.parse(message))", arguments: ["message": String(decoding: data, as: UTF8.self)],
            in: nil, in: .page)
    }
}

/// Keeps the web view where it is and passes on only what its main document says.
@MainActor
private final class McpAppGuardian: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    private let receive: (String) -> Void

    init(receive: @escaping (String) -> Void) { self.receive = receive }

    func webView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.add(Weak(self), name: "mcpApp")
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        #endif
        let web = McpAppWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsLinkPreview = false
        #if os(iOS)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        // The transcript scrolls; the frame inside may still scroll a long page.
        web.scrollView.isScrollEnabled = false
        #else
        web.setValue(false, forKey: "drawsBackground")
        #endif
        return web
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let text = message.body as? String else { return }
        receive(text)
    }

    /// The document itself, and frames its policy lets through. Nothing else, in any window.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let target = action.targetFrame, let url = action.request.url else { return .cancel }
        if target.isMainFrame { return url.absoluteString == "about:blank" ? .allow : .cancel }
        return ["about", "https"].contains(url.scheme) ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        // Never a download.
        response.canShowMIMEType ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        .deny
    }

    /// The content controller keeps its handlers, and the web view keeps the controller.
    private final class Weak: NSObject, WKScriptMessageHandler {
        weak var target: McpAppGuardian?
        init(_ target: McpAppGuardian) { self.target = target }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(controller, didReceive: message)
        }
    }
}

private final class McpAppWebView: WKWebView {
    #if os(macOS)
    /// The transcript scrolls under the pointer. A page that is cut off scrolls itself once it is clicked.
    override func scrollWheel(with event: NSEvent) {
        let clicked = (window?.firstResponder as? NSView)?.isDescendant(of: self) == true
        if clicked, bounds.height >= 720 {
            super.scrollWheel(with: event)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }
    #endif
}
