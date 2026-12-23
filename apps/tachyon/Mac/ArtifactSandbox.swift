import Foundation
import Network
import WebKit

/// Runs the page an agent wrote, cut off from everything around it.
///
/// The code is not trusted: the agent may have been steered by a web page it read.
/// So a page gets no network, no other pages, nothing of the browser pane's sign-ins or
/// of another artifact, and no channel to the app. What it stores is gone when it closes.
/// Several independent layers hold the network shut, because no single one covers every
/// way out:
///
/// - The page is served by the app itself with a CSP that allows only inline code and
///   `data:`/`blob:` resources. (No `sandbox` directive: it adds no protection here and
///   hides the text of script errors, which the agent needs.)
/// - Content rules stop anything that reaches the network layer anyway.
/// - The navigation decider refuses to leave the page, which CSP does not cover.
/// - Lockdown Mode turns off WebRTC, which neither CSP nor content rules cover.
/// - The proxy leads nowhere. When a link is clicked, also by a script, WebKit looks up
///   and connects to its host before it asks the decider, and a host name can carry data.
///   Only this Mac's own addresses bypass the proxy; such a connection stays empty.
///
/// `ArtifactSandboxTests` tries the ways out one by one against a real server.
@MainActor
final class ArtifactSandbox {
    let page: WebPage
    private static let scheme = "tachyon-artifact"

    /// Where the app's own script records problems. The page cannot see this world.
    private static let monitor = WKContentWorld.world(name: "artifact-monitor")

    nonisolated static let contentSecurityPolicy = [
        "default-src 'none'",
        "script-src 'unsafe-inline' 'unsafe-eval' blob:",
        "style-src 'unsafe-inline'",
        "img-src data: blob:",
        "font-src data:",
        "media-src data: blob:",
        "worker-src blob:",
        "connect-src 'none'",
        "frame-src 'none'",
        "object-src 'none'",
        "base-uri 'none'",
        "form-action 'none'",
    ].joined(separator: "; ")

    /// Never falls back to a page without the content rules: no rules, no page.
    init(html: String) async throws {
        var configuration = WebPage.Configuration()
        let store = WKWebsiteDataStore.nonPersistent()
        store.proxyConfigurations = [ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: 1))]
        configuration.websiteDataStore = store
        configuration.urlSchemeHandlers[URLScheme(Self.scheme)!] = ArtifactSchemeHandler(html: html)
        configuration.defaultNavigationPreferences.isLockdownModeEnabled = true
        configuration.userContentController.add(try await Self.networkBlock())
        configuration.userContentController.addUserScript(WKUserScript(
            source: Self.monitorScript, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: Self.monitor))
        page = WebPage(configuration: configuration, navigationDecider: StayOnPage(scheme: Self.scheme))
    }

    /// Loads the page and returns the problems it ran into, for the agent to fix.
    ///
    /// Only what happens while loading is reported. Later errors could carry what the
    /// user typed, and the agent can reach the web.
    func load(settling: Duration = .milliseconds(1500), limit: Duration = .seconds(15)) async -> [String] {
        // A page in an endless loop never finishes loading and answers no questions, so
        // the wait ends on its own.
        let answer = FirstAnswer()
        let loading = Task { answer.give(await loadAndCollect(settling: settling)) }
        let waiting = Task {
            try await Task.sleep(for: limit)
            answer.give(["The page did not finish loading; it may be stuck in an endless loop."])
        }
        defer {
            loading.cancel()
            waiting.cancel()
        }
        return await answer.value
    }

    private func loadAndCollect(settling: Duration) async -> [String] {
        do {
            for try await _ in page.load(URLRequest(url: URL(string: "\(Self.scheme)://artifact/")!)) {}
        } catch {
            return ["The page did not load: \(error.localizedDescription)"]
        }
        try? await Task.sleep(for: settling)
        let problems = try? await page.callJavaScript("return globalThis.problems ?? [];", contentWorld: Self.monitor)
        return problems as? [String] ?? []
    }

    private static let monitorScript = """
        globalThis.problems = [];
        const note = (text) => {
            if (problems.length < 10) problems.push(String(text).slice(0, 500));
        };
        addEventListener("error", (event) => {
            if (event.message) note(`${event.message} (line ${event.lineno})`);
        }, true);
        addEventListener("unhandledrejection", (event) => {
            note(`Unhandled rejection: ${event.reason?.message ?? event.reason}`);
        });
        addEventListener("securitypolicyviolation", (event) => {
            note(`Blocked by the sandbox (${event.effectiveDirective}): ${event.blockedURI}`);
        });
        """

    private static func networkBlock() async throws -> WKContentRuleList {
        // Everything but the page itself and resources that live inside it.
        let rules = """
            [{"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
             {"trigger": {"url-filter": "^\(scheme):"}, "action": {"type": "ignore-previous-rules"}},
             {"trigger": {"url-filter": "^data:"}, "action": {"type": "ignore-previous-rules"}},
             {"trigger": {"url-filter": "^blob:"}, "action": {"type": "ignore-previous-rules"}}]
            """
        guard let list = try await WKContentRuleListStore.default()
            .compileContentRuleList(forIdentifier: "artifact-network-block", encodedContentRuleList: rules) else {
            throw CocoaError(.featureUnsupported)
        }
        return list
    }
}

/// Whichever of two answers comes first; the other one is dropped.
@MainActor
private final class FirstAnswer {
    private var given: [String]?
    private var waiting: CheckedContinuation<[String], Never>?

    func give(_ answer: [String]) {
        guard given == nil else { return }
        given = answer
        waiting?.resume(returning: answer)
        waiting = nil
    }

    var value: [String] {
        get async {
            if let given { return given }
            return await withCheckedContinuation { waiting = $0 }
        }
    }
}

/// Serves the artifact's HTML, with the policy as a real response header.
private struct ArtifactSchemeHandler: URLSchemeHandler {
    let html: String

    func reply(for request: URLRequest) -> AsyncThrowingStream<URLSchemeTaskResult, any Error> {
        AsyncThrowingStream { continuation in
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "text/html; charset=utf-8",
                    "Content-Security-Policy": ArtifactSandbox.contentSecurityPolicy,
                    "Referrer-Policy": "no-referrer",
                    "X-DNS-Prefetch-Control": "off",
                ])!
            continuation.yield(.response(response))
            continuation.yield(.data(Data(html.utf8)))
            continuation.finish()
        }
    }
}

/// The page may load itself once and go nowhere else, in any frame or window.
private struct StayOnPage: WebPage.NavigationDeciding {
    let scheme: String

    func decidePolicy(
        for action: WebPage.NavigationAction, preferences: inout WebPage.NavigationPreferences
    ) async -> WKNavigationActionPolicy {
        guard let target = action.target, target.isMainFrame, let url = action.request.url,
              url.scheme == scheme, url.host() == "artifact" else { return .cancel }
        preferences.isLockdownModeEnabled = true
        return .allow
    }
}
