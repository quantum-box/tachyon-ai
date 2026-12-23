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
        /// Opens a connection that does not say which page it came from.
        var isNameless: Bool { html.contains("TCPHOST") }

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
        // A server each: an ordinary page may still be talking to its own when the next run starts.
        let ordinary = try await LeakServer.start()
        let outside = try await hits(on: ordinary) { html in
            let page = WebPage()
            _ = page.load(html: html, baseURL: ordinary.url(for: "base-page"))
            return page
        }
        let inside = try await hits(on: try await LeakServer.start()) { html in
            let sandbox = try await ArtifactSandbox(html: html)
            _ = await sandbox.load(settling: .zero)
            return sandbox
        }
        for way in Self.waysOut {
            print("way out:", way.name, "outside:", outside.contains(way.name), "inside:", inside.contains(way.name))
        }
        let unseen = Self.waysOut.filter { $0.worksOutside && !outside.contains($0.name) }.map(\.name)
        XCTAssertEqual(unseen, [], "The test server cannot see these, so they prove nothing")
        XCTAssertEqual(inside.sorted(), [])
    }

    /// The names of the ways out that reached the server. Each runs in a page of its own.
    private func hits(on server: LeakServer, open: (String) async throws -> AnyObject) async throws -> Set<String> {
        for start in stride(from: 0, to: Self.waysOut.count, by: 12) {
            var pages: [AnyObject] = []
            print("batch", start, server.url(for: ""), Date())
            for way in Self.waysOut[start..<min(start + 12, Self.waysOut.count)] {
                if way.isNameless { server.expectNameless(from: way.name) }
                let html = "<!doctype html>" + way.html
                    .replacingOccurrences(of: "@import '@'", with: "@import '\(server.url(for: way.name))'")
                    .replacingOccurrences(of: "@font-face", with: "\u{1}")
                    .replacingOccurrences(of: "@import", with: "\u{2}")
                    .replacingOccurrences(of: "@", with: server.url(for: way.name).absoluteString)
                    .replacingOccurrences(of: "\u{1}", with: "@font-face")
                    .replacingOccurrences(of: "\u{2}", with: "@import")
                    .replacingOccurrences(of: "TCPHOST", with: server.tcpHost)
                    .replacingOccurrences(of: "UDPHOST", with: server.udpHost)
                pages.append(try await open(html))
                if way.isNameless { try await Task.sleep(for: .seconds(4)) }
            }
            try await Task.sleep(for: .seconds(3))
            withExtendedLifetime(pages) {}
        }
        return server.names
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

/// A server on this Mac that remembers which paths were asked for.
final class LeakServer: @unchecked Sendable {
    private let http: NWListener
    private let tcp: NWListener
    private let udp: NWListener
    private let queue = DispatchQueue(label: "leak-server")
    private let lock = NSLock()
    private var seen: Set<String> = []
    private var namelessSource: String?

    static func start() async throws -> LeakServer {
        let server = try LeakServer()
        for listener in [server.http, server.tcp, server.udp] {
            while listener.state != .ready {
                if case .failed(let error) = listener.state { throw error }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        return server
    }

    private init() throws {
        http = try NWListener(using: .tcp)
        tcp = try NWListener(using: .tcp)
        udp = try NWListener(using: .udp)
        http.newConnectionHandler = { [self] connection in
            let port = http.port!.rawValue
            connection.start(queue: queue)
            // Counted when it arrives, even if nothing is ever asked for.
            print("connected", port, Date())
            record("connection")
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, _, _ in
                print("server got", port, Date(), data.map { String(decoding: $0.prefix(80), as: UTF8.self) } ?? "nothing")
                let line = String(decoding: data ?? Data(), as: UTF8.self).prefix { $0 != "\r" }
                let path = line.split(separator: " ").dropFirst().first ?? ""
                if let name = path.split(whereSeparator: { "/?".contains($0) }).first { record(String(name)) }
                let reply = "HTTP/1.1 200 OK\r\nAccess-Control-Allow-Origin: *\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        for listener in [tcp, udp] {
            listener.newConnectionHandler = { [self] connection in
                connection.start(queue: queue)
                record(lock.withLock { namelessSource } ?? "nameless")
            }
        }
        for listener in [http, tcp, udp] { listener.start(queue: queue) }
    }

    private func record(_ name: String) { lock.withLock { _ = seen.insert(name) } }
    func expectNameless(from name: String) { lock.withLock { namelessSource = name } }
    var names: Set<String> { lock.withLock { seen } }

    func url(for name: String) -> URL { URL(string: "http://localhost:\(http.port!.rawValue)/\(name)")! }
    var tcpHost: String { "\(Self.address):\(tcp.port!.rawValue)" }
    var udpHost: String { "\(Self.address):\(udp.port!.rawValue)" }

    /// This Mac's own address on the network: WebRTC does not use the loopback one.
    private static let address: String = {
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
