import WebKit
import XCTest
@testable import TachyonAI

/// Temporary: which proxy setting stops the connection a clicked link opens.
@MainActor
final class DNSSpikeTests: XCTestCase {
    static let ways: [(String, String)] = [
        ("click", "const a = document.createElement('a'); a.href = '@'; document.body.append(a); a.click()"),
        ("detached", "const a = document.createElement('a'); a.href = '@'; a.click()"),
        ("download", "const a = document.createElement('a'); a.href = '@'; a.download = 'x'; document.body.append(a); a.click()"),
        ("frame", "const f = document.createElement('iframe'); document.body.append(f); const a = f.contentDocument.createElement('a'); a.href = '@'; f.contentDocument.body.append(a); a.click()"),
    ]

    func testProxies() async throws {
        for proxied in 0...2 {
            var open: [(String, LeakServer, ArtifactSandbox)] = []
            for (name, script) in Self.ways {
                for host in ["localhost", "127.0.0.1", "p\(proxied)-\(name).example.com"] {
                    let server = try await LeakServer.start()
                    let url = server.url(for: name).absoluteString.replacingOccurrences(of: "localhost:", with: host + ":")
                    let box = try await ArtifactSandbox(
                        html: "<!doctype html><body><script>" + script.replacingOccurrences(of: "@", with: url) + "</script>",
                        proxied: proxied)
                    _ = await box.load(settling: .zero)
                    open.append((host + " " + name, server, box))
                }
            }
            try await Task.sleep(for: .seconds(6))
            for (name, server, _) in open { print("WAY proxy", proxied, name, "reached:", server.wasReached) }
        }
    }
}
