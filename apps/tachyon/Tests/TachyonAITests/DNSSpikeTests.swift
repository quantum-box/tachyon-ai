import WebKit
import XCTest
@testable import TachyonAI

@MainActor
final class DNSSpikeTests: XCTestCase {
    static let ways: [(String, String)] = [
        ("dnsprefetch", "<link rel=dns-prefetch href='//HOST'>"),
        ("dnsprefetchon", "<meta http-equiv=x-dns-prefetch-control content=on><link rel=dns-prefetch href='//HOST'>"),
        ("anchor", "<meta http-equiv=x-dns-prefetch-control content=on><a href='http://HOST/'>x</a>"),
        ("preconnect", "<link rel=preconnect href='https://HOST'>"),
        ("img", "<img src='https://HOST/'>"),
        ("fetch", "<script>fetch('https://HOST/')</script>"),
        ("ws", "<script>new WebSocket('wss://HOST/')</script>"),
        ("nav", "<script>location.href='https://HOST/'</script>"),
        ("rtc", "<script>const c=new RTCPeerConnection({iceServers:[{urls:'stun:HOST:3478'}]});c.createDataChannel('x');c.createOffer().then(o=>c.setLocalDescription(o))</script>"),
        ("wt", "<script>new WebTransport('https://HOST/')</script>"),
    ]
    func testDNS() async throws {
        var keep: [AnyObject] = []
        for (name, html) in Self.ways {
            let page = WebPage()
            _ = page.load(html: html.replacingOccurrences(of: "HOST", with: "outside-\(name).example.com"), baseURL: URL(string: "http://localhost/")!)
            keep.append(page)
            let box = try await ArtifactSandbox(html: html.replacingOccurrences(of: "HOST", with: "inside-\(name).example.com"))
            _ = await box.load(settling: .zero)
            keep.append(box)
        }
        try await Task.sleep(for: .seconds(8))
        withExtendedLifetime(keep) {}
    }
}
