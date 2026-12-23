import WebKit
import XCTest
@testable import TachyonAI

/// Temporary: finds which way out opens a connection without sending anything.
@MainActor
final class DNSSpikeTests: XCTestCase {
    static let ways: [(String, String)] = [
        ("nothing", "<p>x"),
        ("blank-frame-image", "<script>const f = document.createElement('iframe'); document.body.append(f); f.contentDocument.body.innerHTML = '<img src=\"@\">'</script>"),
        ("javascript-frame", "<script>const f = document.createElement('iframe'); f.src = `javascript:fetch('@', {mode: 'no-cors'})`; document.body.append(f)</script>"),
        ("blob-frame", "<script>const f = document.createElement('iframe'); f.src = URL.createObjectURL(new Blob([`<img src='@'>`], {type: 'text/html'})); document.body.append(f)</script>"),
        ("blob-navigation", "<script>location.href = URL.createObjectURL(new Blob([`<img src='@'>`], {type: 'text/html'}))</script>"),
        ("document-write", "<script>document.open(); document.write(`<img src='@'>`); document.close()</script>"),
        ("service-worker", "<script>navigator.serviceWorker.register('@')</script>"),
        ("img", "<img src='@'>"),
        ("img-srcset", "<img srcset='@ 1x'>"),
        ("webtransport", "<script>new WebTransport('S@')</script>"),
        ("webtransport-pool", "<script>new WebTransport('S@', {allowPooling: true})</script>"),
        ("webtransport-tcp", "<script>new WebTransport('S@', {requireUnreliable: false})</script>"),
        ("webtransport-worker", "<script>new Worker(URL.createObjectURL(new Blob([`new WebTransport('S@')`])))</script>"),
        ("webtransport-frame", "<script>const f = document.createElement('iframe'); document.body.append(f); new f.contentWindow.WebTransport('S@')</script>"),
        ("webtransport-deleted", "<script>delete window.WebTransport; try { new WebTransport('S@') } catch {}</script>"),
        ("fetch-https", "<script>fetch('S@', {mode: 'no-cors'})</script>"),
        ("img-https", "<img src='S@'>"),
        ("preconnect-https", "<link rel=preconnect href='S@'>"),
        ("websocket-https", "<script>new WebSocket('S@'.replace('https', 'wss'))</script>"),
    ]

    func testWhichWayConnects() async throws {
        for (name, html) in Self.ways {
            for host in ["localhost", "127.0.0.1"] {
                for lockdown in [true, false] {
                    let server = try await LeakServer.start()
                    let url = server.url(for: name).absoluteString.replacingOccurrences(of: "localhost", with: host)
                    let filled = "<!doctype html><body>" + html
                        .replacingOccurrences(of: "S@", with: url.replacingOccurrences(of: "http:", with: "https:"))
                        .replacingOccurrences(of: "@", with: url)
                    let box = try await ArtifactSandbox(html: filled, lockdown: lockdown)
                    let problems = await box.load(settling: .zero)
                    try await Task.sleep(for: .seconds(4))
                    print("WAY", name, host, "lockdown:", lockdown, "seen:", server.names.sorted(), "problems:", problems)
                    withExtendedLifetime(box) {}
                }
            }
        }
        let box = try await ArtifactSandbox(html: """
            <!doctype html><script>
            const w = new Worker(URL.createObjectURL(new Blob([`postMessage(typeof WebTransport)`])));
            w.onmessage = (e) => { document.title = [typeof WebTransport, e.data, typeof RTCPeerConnection].join(); };
            </script>
            """)
        _ = await box.load()
        print("WAY types page,worker,rtc:", box.page.title)
    }
}
