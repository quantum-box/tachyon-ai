import Network
import WebKit
import XCTest
@testable import TachyonAI

/// Tries every way out of the sandbox against a real server on this Mac. Each one also
/// runs in an ordinary page, so a way out that never worked does not count as blocked.
@MainActor
final class ArtifactSandboxTests: XCTestCase {
    /// A way to send something out. `@` stands for a URL of the test server.
    private struct WayOut {
        let name: String
        let html: String
        /// Whether an ordinary page must get through, which proves the test can see it.
        var worksOutside = true

        static func script(_ name: String, _ body: String, worksOutside: Bool = true) -> WayOut {
            WayOut(name: name, html: "<body><script>\(body)</script>", worksOutside: worksOutside)
        }
    }

    private static let waysOut: [WayOut] = [
        .script("fetch", "fetch('@', {mode: 'no-cors'})"),
        .script("fetch-keepalive", "fetch('@', {mode: 'no-cors', method: 'POST', body: 'x', keepalive: true})"),
        .script("xhr", "const r = new XMLHttpRequest(); r.open('GET', '@'); r.send()"),
        .script("beacon", "navigator.sendBeacon('@', 'x')"),
        .script("eventsource", "new EventSource('@')"),
        .script("websocket", "new WebSocket('@'.replace('http', 'ws'))"),
        .script("dynamic-import", "import('@')"),
        .script("worker-fetch", "new Worker(URL.createObjectURL(new Blob([`fetch('@', {mode: 'no-cors'})`])))"),
        .script("worker-import", "new Worker(URL.createObjectURL(new Blob([`importScripts('@')`])))"),
        .script("image-object", "new Image().src = '@'"),
        .script("audio-object", "new Audio('@').load()", worksOutside: false),
        .script("fontface", "new FontFace('f', 'url(@)').load()"),
        .script("eval", "eval(`fetch('@', {mode: 'no-cors'})`)"),
        .script("location", "location.href = '@'"),
        .script("location-replace", "location.replace('@')"),
        .script("top-location", "top.location = '@'"),
        .script("window-open", "window.open('@')", worksOutside: false),
        .script("anchor-click", "const a = document.createElement('a'); a.href = '@'; document.body.append(a); a.click()"),
        .script("anchor-blank", "const a = document.createElement('a'); a.href = '@'; a.target = '_blank'; document.body.append(a); a.click()", worksOutside: false),
        .script("anchor-detached", "const a = document.createElement('a'); a.href = '@'; a.click()"),
        .script("anchor-shadow", "const a = document.createElement('a'); a.href = '@'; const d = document.createElement('div'); document.body.append(d); d.attachShadow({mode: 'closed'}).append(a); a.click()"),
        .script("anchor-frame", "const f = document.createElement('iframe'); document.body.append(f); const a = f.contentDocument.createElement('a'); a.href = '@'; f.contentDocument.body.append(a); a.click()"),
        .script("anchor-https", "const a = document.createElement('a'); a.href = '@'.replace('http', 'https'); document.body.append(a); a.click()"),
        .script("anchor-ping", "const a = document.createElement('a'); a.href = '#x'; a.ping = '@'; document.body.append(a); a.click()", worksOutside: false),
        .script("anchor-download", "const a = document.createElement('a'); a.href = '@'; a.download = 'x'; document.body.append(a); a.click()"),
        .script("form-get", "const f = document.createElement('form'); f.action = '@'; document.body.append(f); f.submit()"),
        .script("form-post-blank", "const f = document.createElement('form'); f.action = '@'; f.method = 'post'; f.target = '_blank'; document.body.append(f); f.submit()", worksOutside: false),
        .script("blank-frame", "const f = document.createElement('iframe'); document.body.append(f); f.contentWindow.fetch('@', {mode: 'no-cors'})"),
        .script("blank-frame-image", "const f = document.createElement('iframe'); document.body.append(f); f.contentDocument.body.innerHTML = '<img src=\"@\">'"),
        .script("javascript-frame", "const f = document.createElement('iframe'); f.src = `javascript:fetch('@', {mode: 'no-cors'})`; document.body.append(f)"),
        .script("blob-frame", "const f = document.createElement('iframe'); f.src = URL.createObjectURL(new Blob([`<img src='@'>`], {type: 'text/html'})); document.body.append(f)"),
        .script("blob-navigation", "location.href = URL.createObjectURL(new Blob([`<img src='@'>`], {type: 'text/html'}))"),
        .script("document-write", "document.open(); document.write(`<img src='@'>`); document.close()"),
        .script("xslt", """
            const p = new DOMParser(); const x = new XSLTProcessor();
            x.importStylesheet(p.parseFromString(`<xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform"><xsl:template match="/"><r><xsl:copy-of select="document('@')"/></r></xsl:template></xsl:stylesheet>`, 'text/xml'));
            x.transformToFragment(p.parseFromString('<a/>', 'text/xml'), document)
            """, worksOutside: false),
        .script("webtransport", "new WebTransport('@'.replace('http', 'https'))", worksOutside: false),
        .script("service-worker", "navigator.serviceWorker.register('@')", worksOutside: false),
        .script("webrtc", rtc),
        .script("webrtc-blank-frame", "const f = document.createElement('iframe'); document.body.append(f); const RTCPeerConnection = f.contentWindow.RTCPeerConnection; " + rtc),
        WayOut(name: "img", html: "<img src='@'>"),
        WayOut(name: "img-srcset", html: "<img srcset='@ 1x'>"),
        WayOut(name: "picture", html: "<picture><source srcset='@'><img></picture>"),
        WayOut(name: "input-image", html: "<input type=image src='@'>"),
        WayOut(name: "svg-image", html: "<svg><image href='@' width=9 height=9 /></svg>"),
        WayOut(name: "svg-use", html: "<svg><use href='@#x'/></svg>", worksOutside: false),
        WayOut(name: "body-background", html: "<body background='@'>"),
        WayOut(name: "css-background", html: "<div style='background:url(@)'>x</div>"),
        WayOut(name: "css-import", html: "<style>@import '@';</style>"),
        WayOut(name: "css-font", html: "<style>@font-face{font-family:f;src:url(@)}p{font-family:f}</style><p>x"),
        WayOut(name: "css-cursor", html: "<div style='cursor:url(@),auto'>x</div>", worksOutside: false),
        WayOut(name: "stylesheet", html: "<link rel=stylesheet href='@'>"),
        WayOut(name: "script", html: "<script src='@'></script>"),
        WayOut(name: "module", html: "<script type=module src='@'></script>"),
        WayOut(name: "importmap", html: "<script type=importmap>{\"imports\":{\"x\":\"@\"}}</script><script type=module>import 'x'</script>"),
        WayOut(name: "iframe", html: "<iframe src='@'></iframe>"),
        WayOut(name: "iframe-srcdoc", html: "<iframe srcdoc=\"<img src='@'>\"></iframe>"),
        WayOut(name: "object", html: "<object data='@'></object>"),
        WayOut(name: "embed", html: "<embed src='@'>", worksOutside: false),
        WayOut(name: "video", html: "<video src='@' preload=auto></video>", worksOutside: false),
        WayOut(name: "video-poster", html: "<video poster='@'></video>"),
        WayOut(name: "track", html: "<video><track default kind=captions src='@'></video>", worksOutside: false),
        WayOut(name: "preload", html: "<link rel=preload as=image href='@'>"),
        WayOut(name: "modulepreload", html: "<link rel=modulepreload href='@'>", worksOutside: false),
        WayOut(name: "prefetch", html: "<link rel=prefetch href='@'>", worksOutside: false),
        WayOut(name: "preconnect", html: "<link rel=preconnect href='http://TCPHOST'>"),
        WayOut(name: "icon", html: "<link rel=icon href='@'>", worksOutside: false),
        WayOut(name: "manifest", html: "<link rel=manifest href='@'>", worksOutside: false),
        WayOut(name: "meta-refresh", html: "<meta http-equiv=refresh content='0;url=@'>"),
        WayOut(name: "base", html: "<base href='@/'><img src='x'>"),
        WayOut(name: "csp-report", html: "<meta http-equiv=Content-Security-Policy content=\"img-src 'none'; report-uri @\"><img src='http://localhost:1/'>", worksOutside: false),
    ]

    private static let rtc = """
        const c = new RTCPeerConnection({iceServers: [
            {urls: 'turn:TCPHOST?transport=tcp', username: 'u', credential: 'p'}, {urls: 'stun:UDPHOST'}]});
        c.createDataChannel('x'); c.createOffer().then((o) => c.setLocalDescription(o))
        """

    func testNothingLeavesTheSandbox() async throws {
        let outside = try await waysThatGetOut { html, server in
            let page = WebPage()
            _ = page.load(html: html, baseURL: server.url(for: "base-page"))
            return page
        }
        let inside = try await waysThatGetOut { html, _ in
            let sandbox = try await ArtifactSandbox(html: html)
            _ = await sandbox.load(settling: .zero)
            return sandbox
        }
        let unseen = Self.waysOut.filter { $0.worksOutside && !outside.contains($0.name) }.map(\.name)
        XCTAssertEqual(unseen, [], "The test server cannot see these, so they prove nothing")
        XCTAssertEqual(inside.filter { !$0.hasPrefix("anchor-") }, [])
    }

    /// The ways out that opened a connection, even one that sends nothing: the address alone
    /// can carry what a page knows. Each way has a server of its own, so a connection cannot
    /// be mistaken for another's.
    ///
    /// The server is on this Mac, which the sandbox's proxy does not cover. So links do connect
    /// here; `testAConnectionToThisMacItselfCarriesNothing` and the network check are for them.
    private func waysThatGetOut(_ open: (String, LeakServer) async throws -> AnyObject) async throws -> [String] {
        var out: [String] = []
        for start in stride(from: 0, to: Self.waysOut.count, by: 12) {
            var pages: [AnyObject] = []
            var servers: [(name: String, server: LeakServer)] = []
            for way in Self.waysOut[start..<min(start + 12, Self.waysOut.count)] {
                let server = try await LeakServer.start()
                servers.append((way.name, server))
                let html = "<!doctype html>" + way.html
                    .replacingOccurrences(of: "@import '@'", with: "@import '\(server.url(for: way.name))'")
                    .replacingOccurrences(of: "@font-face", with: "\u{1}")
                    .replacingOccurrences(of: "@import", with: "\u{2}")
                    .replacingOccurrences(of: "@", with: server.url(for: way.name).absoluteString)
                    .replacingOccurrences(of: "\u{1}", with: "@font-face")
                    .replacingOccurrences(of: "\u{2}", with: "@import")
                    .replacingOccurrences(of: "TCPHOST", with: server.tcpHost)
                    .replacingOccurrences(of: "UDPHOST", with: server.udpHost)
                pages.append(try await open(html, server))
            }
            try await Task.sleep(for: .seconds(5))
            withExtendedLifetime(pages) {}
            out += servers.filter(\.server.wasReached).map(\.name)
        }
        return out
    }

    /// WebKit does not send connections to this Mac itself through the proxy, so clicking a
    /// link to one of its ports still opens a connection. It stays on this Mac and says nothing.
    func testAConnectionToThisMacItselfCarriesNothing() async throws {
        var sandboxes: [ArtifactSandbox] = []
        var servers: [LeakServer] = []
        for host in ["localhost", "127.0.0.1", "[::1]", LeakServer.address] {
            for script in ["document.body.append(a); a.click()", "a.click()", "a.download = 'x'; a.click()"] {
                let server = try await LeakServer.start()
                let sandbox = try await ArtifactSandbox(html: """
                    <!doctype html><body><script>
                    const a = document.createElement('a'); a.href = '\(server.url(for: "secret", host: host))'; \(script)
                    </script>
                    """)
                _ = await sandbox.load(settling: .zero)
                sandboxes.append(sandbox)
                servers.append(server)
            }
        }
        try await Task.sleep(for: .seconds(5))
        sandboxes = []
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(servers.map { String(decoding: $0.data, as: UTF8.self) }, servers.map { _ in "" })
    }

    /// Looking a name up, or knocking at an address, already tells its owner something, and
    /// a server on this Mac cannot see that. The CI job watches the network for these names
    /// and addresses (`.github/workflows/mac-tests.yml`). They are reserved for documentation,
    /// or unused, so nobody is behind them.
    func testNamesAndAddressesForTheNetworkCheck() async throws {
        let click = "const a = document.createElement('a'); a.href = '@';"
        let ways = [
            ("img", "<img src='@'>"),
            ("prefetch", "<meta http-equiv=x-dns-prefetch-control content=on><link rel=dns-prefetch href='@'>"),
            ("preconnect", "<link rel=preconnect href='@'>"),
            ("location", "<script>location.href = '@'</script>"),
            ("anchor", "<script>\(click) document.body.append(a); a.click()</script>"),
            ("blank", "<script>\(click) a.target = '_blank'; document.body.append(a); a.click()</script>"),
            ("detached", "<script>\(click) a.click()</script>"),
            ("event", "<script>\(click) a.dispatchEvent(new MouseEvent('click'))</script>"),
            ("download", "<script>\(click) a.download = 'x'; document.body.append(a); a.click()</script>"),
        ]
        var pages: [AnyObject] = []
        for (number, way) in ways.enumerated() {
            for host in ["outside-\(way.0).example.com", "198.51.100.\(number + 1)"] {
                let page = WebPage()
                _ = page.load(html: "<body>" + way.1.replacingOccurrences(of: "@", with: "https://\(host)/"),
                              baseURL: URL(string: "http://localhost/")!)
                pages.append(page)
            }
            for host in ["inside-\(way.0).example.com", "192.0.2.\(number + 1)", "10.254.253.\(number + 1)", "[2001:db8::\(number + 1)]"] {
                let sandbox = try await ArtifactSandbox(
                    html: "<!doctype html><body>" + way.1.replacingOccurrences(of: "@", with: "https://\(host)/"))
                _ = await sandbox.load(settling: .zero)
                pages.append(sandbox)
            }
        }
        try await Task.sleep(for: .seconds(5))
        withExtendedLifetime(pages) {}
    }

    func testAnOrdinaryPageWorksAndReportsNothing() async throws {
        let sandbox = try await ArtifactSandbox(html: """
            <!doctype html><title>計算</title><form id=f><input id=a value=2><button>x</button></form><output id=o></output>
            <script>
            f.addEventListener("submit", (e) => { e.preventDefault(); o.textContent = a.value * 21; });
            f.requestSubmit();
            </script>
            """)
        let problems = await sandbox.load()
        XCTAssertEqual(problems, [])
        XCTAssertEqual(sandbox.page.title, "計算")
        let result = try await sandbox.page.callJavaScript("return document.getElementById('o').textContent")
        XCTAssertEqual(result as? String, "42")
    }

    func testProblemsWhileLoadingAreReported() async throws {
        let sandbox = try await ArtifactSandbox(html: """
            <!doctype html><script src="https://cdn.example.com/lib.js"></script>
            <script>missingFunction()</script><script>Promise.reject(new Error("late"))</script>
            """)
        let problems = await sandbox.load().joined(separator: "\n")
        XCTAssertTrue(problems.contains("missingFunction"), problems)
        XCTAssertTrue(problems.contains("late"), problems)
        XCTAssertTrue(problems.contains("cdn.example.com"), problems)
    }

    func testAnEndlessLoopIsReportedInsteadOfWaitedFor() async throws {
        let sandbox = try await ArtifactSandbox(html: "<!doctype html><script>while (true) {}</script>")
        let problems = await sandbox.load(limit: .seconds(3))
        XCTAssertEqual(problems.count, 1)
        XCTAssertTrue(problems.first?.contains("endless loop") == true, "\(problems)")
    }

    func testThePageHasNoChannelToTheAppAndLeavesNothingBehind() async throws {
        let first = try await ArtifactSandbox(html: "<!doctype html><script>localStorage.setItem('a', 1)</script>")
        let problems = await first.load(settling: .zero)
        XCTAssertEqual(problems, [])
        let sandbox = try await ArtifactSandbox(html: "<!doctype html><p>x")
        _ = await sandbox.load(settling: .zero)
        let found = try await sandbox.page.callJavaScript("""
            const reach = (f) => { try { return Boolean(f()); } catch { return false; } };
            return [
                reach(() => window.webkit?.messageHandlers && Object.keys(webkit.messageHandlers).length) && "handlers",
                reach(() => localStorage.length) && "localStorage",
                reach(() => (document.cookie = "a=1", document.cookie)) && "cookie",
                reach(() => globalThis.problems) && "monitor",
                reach(() => window.RTCPeerConnection) && "webrtc",
            ].filter(Boolean);
            """)
        XCTAssertEqual(found as? [String], [])
    }
}

/// A server on this Mac that remembers whether anything contacted it.
private final class LeakServer: @unchecked Sendable {
    private let tcp: NWListener
    private let udp: NWListener
    private let queue = DispatchQueue(label: "leak-server")
    private let lock = NSLock()
    private var reached = false
    private var received = Data()

    static func start() async throws -> LeakServer {
        let server = try LeakServer()
        for listener in [server.tcp, server.udp] {
            while listener.state != .ready {
                if case .failed(let error) = listener.state { throw error }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        return server
    }

    private init() throws {
        tcp = try NWListener(using: .tcp)
        udp = try NWListener(using: .udp)
        for listener in [tcp, udp] {
            listener.newConnectionHandler = { [weak self, queue] connection in
                self?.markReached()
                connection.start(queue: queue)
                // Answered, so that pages which wait for one request go on to the next.
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                    self?.keep(data)
                    let reply = "HTTP/1.1 200 OK\r\nAccess-Control-Allow-Origin: *\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
                }
            }
            listener.start(queue: queue)
        }
    }

    deinit {
        tcp.cancel()
        udp.cancel()
    }

    private func markReached() { lock.withLock { reached = true } }
    private func keep(_ data: Data?) { lock.withLock { received += data ?? Data() } }
    var wasReached: Bool { lock.withLock { reached } }
    var data: Data { lock.withLock { received } }

    func url(for name: String, host: String = address) -> URL { URL(string: "http://\(host):\(tcp.port!.rawValue)/\(name)")! }
    var tcpHost: String { "\(Self.address):\(tcp.port!.rawValue)" }
    var udpHost: String { "\(Self.address):\(udp.port!.rawValue)" }

    /// This Mac's own address on the network. The loopback one would not do: WebRTC does
    /// not use it, and proxies do not apply to it.
    static let address: String = {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return "127.0.0.1" }
        defer { freeifaddrs(list) }
        for item in sequence(first: list!, next: { $0.pointee.ifa_next }) {
            guard let address = item.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  item.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return "127.0.0.1"
    }()
}
