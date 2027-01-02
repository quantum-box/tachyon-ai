import CryptoKit
import ImageIO
import Network
import Security
import XCTest
@testable import TachyonAI

private func bytes(_ hex: String) -> Data {
    let digits = Array(hex)
    return Data(stride(from: 0, to: digits.count, by: 2).map { UInt8(String(digits[$0...($0 + 1)]), radix: 16)! })
}

private final class MemoryVault: PiRemoteVault {
    var values: [String: Data] = [:]
    func read(_ scope: String) throws -> Data? { values[scope] }
    func write(_ data: Data?, _ scope: String) throws { values[scope] = data }
}

@MainActor
private func eventually(_ what: String, seconds: Double = 5, file: StaticString = #filePath, line: UInt = #line,
                        _ condition: () -> Bool) async {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    XCTFail("Timed out: \(what)", file: file, line: line)
}

final class PiRemoteNoiseTests: XCTestCase {
    private struct Vector: Decodable {
        struct Message: Decodable { let payload, ciphertext: String }
        let protocol_name, init_prologue, init_static, init_ephemeral, resp_static, resp_ephemeral, handshake_hash: String
        let init_psks: [String]?
        let messages: [Message]
    }

    private func vectors() throws -> [Vector] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("noise-vectors.json")
        return try JSONDecoder().decode([Vector].self, from: Data(contentsOf: url))
    }

    func testPublicVectors() throws {
        let vectors = try vectors()
        XCTAssertEqual(vectors.map(\.protocol_name), ["Noise_KK_25519_ChaChaPoly_SHA256", "Noise_XXpsk3_25519_ChaChaPoly_SHA256"])
        for vector in vectors {
            func key(_ hex: String) throws -> Curve25519.KeyAgreement.PrivateKey { try .init(rawRepresentation: bytes(hex)) }
            let (phone, mac) = (try key(vector.init_static), try key(vector.resp_static))
            func side(_ initiator: Bool) throws -> NoiseHandshake {
                let pattern: NoiseHandshake.Pattern = vector.init_psks.map { .pairing(secret: bytes($0[0])) }
                    ?? .paired(peer: (initiator ? mac : phone).publicKey)
                return try NoiseHandshake(pattern, initiator: initiator, own: initiator ? phone : mac,
                                          prologue: bytes(vector.init_prologue),
                                          ephemeral: key(initiator ? vector.init_ephemeral : vector.resp_ephemeral))
            }
            var (a, b) = (try side(true), try side(false))
            var index = 0
            while !a.finished {
                let message = vector.messages[index]
                let sent: Data
                if index % 2 == 0 {
                    sent = try a.write(bytes(message.payload))
                    XCTAssertEqual(try b.read(sent), bytes(message.payload))
                } else {
                    sent = try b.write(bytes(message.payload))
                    XCTAssertEqual(try a.read(sent), bytes(message.payload))
                }
                XCTAssertEqual(sent, bytes(message.ciphertext))
                index += 1
            }
            var ((phoneSide, hash), (macSide, other)) = (try a.finish(), try b.finish())
            XCTAssertEqual(hash, bytes(vector.handshake_hash))
            XCTAssertEqual(other, hash)
            XCTAssertEqual(a.peer?.rawRepresentation, mac.publicKey.rawRepresentation)
            for (offset, message) in vector.messages.enumerated().dropFirst(index) {
                let payload = bytes(message.payload)
                if offset % 2 == 0 {
                    XCTAssertEqual(try phoneSide.sending.seal(payload), bytes(message.ciphertext))
                    XCTAssertEqual(try macSide.receiving.open(bytes(message.ciphertext)), payload)
                } else {
                    XCTAssertEqual(try macSide.sending.seal(payload), bytes(message.ciphertext))
                    XCTAssertEqual(try phoneSide.receiving.open(bytes(message.ciphertext)), payload)
                }
            }
        }
    }

    private func pair(phoneSecret: Data, macSecret: Data) throws -> (NoiseHandshake, NoiseHandshake) {
        (try NoiseHandshake(.pairing(secret: phoneSecret), initiator: true, own: .init(), prologue: Data()),
         try NoiseHandshake(.pairing(secret: macSecret), initiator: false, own: .init(), prologue: Data()))
    }

    func testChangedRepeatedAndReorderedFramesDoNotOpen() throws {
        let secret = Data(repeating: 7, count: 32)
        var (a, b) = try pair(phoneSecret: secret, macSecret: secret)
        _ = try b.read(a.write())
        _ = try a.read(b.write())
        _ = try b.read(a.write())
        var (phone, mac) = (try a.finish().0, try b.finish().0)
        let first = try phone.sending.seal(Data("one".utf8))
        let second = try phone.sending.seal(Data("two".utf8))
        for index in first.indices {
            var changed = first
            changed[index] ^= 1
            XCTAssertThrowsError(try mac.receiving.open(changed))
        }
        XCTAssertThrowsError(try mac.receiving.open(second))
        XCTAssertThrowsError(try mac.receiving.open(first.dropLast()))
        XCTAssertThrowsError(try mac.receiving.open(Data()))
        XCTAssertEqual(try mac.receiving.open(first), Data("one".utf8))
        XCTAssertThrowsError(try mac.receiving.open(first))
        XCTAssertThrowsError(try phone.receiving.open(second))
        XCTAssertEqual(try mac.receiving.open(second), Data("two".utf8))
    }

    func testAnotherSecretOrKeyEndsTheHandshake() throws {
        var (a, b) = try pair(phoneSecret: Data(repeating: 1, count: 32), macSecret: Data(repeating: 2, count: 32))
        _ = try b.read(a.write())
        _ = try a.read(b.write())
        XCTAssertThrowsError(try b.read(a.write()))

        let (phone, mac, stranger) = (Curve25519.KeyAgreement.PrivateKey(), Curve25519.KeyAgreement.PrivateKey(),
                                      Curve25519.KeyAgreement.PrivateKey())
        var claimed = try NoiseHandshake(.paired(peer: mac.publicKey), initiator: true, own: stranger, prologue: Data())
        var serving = try NoiseHandshake(.paired(peer: phone.publicKey), initiator: false, own: mac, prologue: Data())
        XCTAssertThrowsError(try serving.read(claimed.write()))
    }
}

final class PiRemoteFormatTests: XCTestCase {
    private let host = "rh_" + String(repeating: "a0", count: 13)
    private let key = String(repeating: "0f", count: 32)
    private let secret = String(repeating: "A", count: 43)

    private func link(_ query: String) -> String { "tachyon-ai://pi-remote?" + query }
    private var good: String { link("v=1&host=\(host)&key=\(key)&secret=\(secret)") }

    func testLinkInAnyOrderAndPasted() throws {
        let parsed = try PiRemoteLink(good)
        XCTAssertEqual(parsed.host, host)
        XCTAssertEqual(parsed.key, Data(repeating: 15, count: 32))
        XCTAssertEqual(parsed.secret, Data(count: 32))
        XCTAssertEqual(try PiRemoteLink("  \n" + good + "\n"), parsed)
        XCTAssertEqual(try PiRemoteLink(good + "="), parsed)
        XCTAssertEqual(try PiRemoteLink(link("secret=\(secret)&key=\(key)&host=\(host)&v=1")), parsed)
        let both = link("v=1&host=\(host)&key=\(key)&secret=" + "-_" + String(repeating: "A", count: 41))
        XCTAssertEqual(try PiRemoteLink(both).secret.prefix(2), Data([0xfb, 0xf0]))
    }

    func testHostileLinks() {
        let bad = [
            "", "https://pi-remote?v=1", good.replacingOccurrences(of: "tachyon-ai", with: "https"),
            good.replacingOccurrences(of: "pi-remote", with: "pi-remote.example.com"),
            good.replacingOccurrences(of: "pi-remote", with: "me@pi-remote"),
            good.replacingOccurrences(of: "pi-remote", with: "pi-remote:80"),
            good.replacingOccurrences(of: "?", with: "/pair?"),
            good + "#x", good + "&host=\(host)", good + "&v=1", good + "&next=1", good + "%00",
            good + "\n" + good,
            link("v=1&host=\(host)&key=\(key)"), link("host=\(host)&key=\(key)&secret=\(secret)"),
            link("v=&host=\(host)&key=\(key)&secret=\(secret)"), link("v=１&host=\(host)&key=\(key)&secret=\(secret)"),
            link("v=1&host=rh_short&key=\(key)&secret=\(secret)"),
            link("v=1&host=\(host.uppercased())&key=\(key)&secret=\(secret)"),
            link("v=1&host=\(host)/..&key=\(key)&secret=\(secret)"),
            link("v=1&host=\(host)&key=\(key.uppercased())&secret=\(secret)"),
            link("v=1&host=\(host)&key=\(key.dropLast())g&secret=\(secret)"),
            link("v=1&host=\(host)&key=\(key)0f&secret=\(secret)"),
            link("v=1&host=\(host)&key=\(String(repeating: "0", count: 64))&secret=\(secret)"),
            link("v=1&host=\(host)&key=\(key)&secret=\(secret.dropLast())"),
            link("v=1&host=\(host)&key=\(key)&secret=\(secret.dropLast())B"),
            link("v=1&host=\(host)&key=\(key)&secret=\(secret.dropLast())+"),
            link("v=1&host=\(host)&key=\(key)&secret=\(secret)A"),
            good + String(repeating: "a", count: 600),
        ]
        for text in bad {
            XCTAssertThrowsError(try PiRemoteLink(text), text) { XCTAssertEqual($0 as? PiRemoteLink.Failure, .invalid, text) }
        }
        for version in ["0", "2", "10"] {
            XCTAssertThrowsError(try PiRemoteLink(link("v=\(version)&other=1"))) {
                XCTAssertEqual($0 as? PiRemoteLink.Failure, .version)
            }
        }
    }

    func testChunksAndLimits() throws {
        for size in [0, 1, 64_999, 65_000, 65_001, 130_000, 200_001, PiRemoteFraming.maxMessage] {
            let message = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31) })
            let chunks = try PiRemoteFraming.split(message)
            XCTAssertEqual(chunks.count, max(1, (size + 64_999) / 65_000))
            XCTAssertTrue(chunks.allSatisfy { $0.count + 16 <= PiRemoteFraming.maxFrame })
            XCTAssertEqual(chunks.map { $0.first! }, Array(repeating: 1, count: chunks.count - 1) + [0])
            var framing = PiRemoteFraming()
            for chunk in chunks.dropLast() { XCTAssertNil(try framing.join(chunk)) }
            XCTAssertEqual(try framing.join(chunks.last!), message)
            XCTAssertEqual(try framing.join(Data([0, 9])), Data([9]), "starts over after a message")
        }
        XCTAssertThrowsError(try PiRemoteFraming.split(Data(count: PiRemoteFraming.maxMessage + 1)))
        var framing = PiRemoteFraming()
        XCTAssertThrowsError(try framing.join(Data()))
        XCTAssertThrowsError(try framing.join(Data([2, 1])))
        XCTAssertThrowsError(try framing.join(Data([1])), "an endless row of empty chunks")
        XCTAssertThrowsError(try framing.join(Data([0]) + Data(count: 65_001)))
        let full = Data([1]) + Data(count: 65_000)
        for _ in 0..<(PiRemoteFraming.maxMessage / 65_000) { XCTAssertNil(try framing.join(full)) }
        XCTAssertThrowsError(try framing.join(full))
    }

    @MainActor
    func testDigitsAndLabels() {
        XCTAssertEqual(PiRemotePairing.digits(Data([0, 0, 0, 7, 255])), "000007")
        XCTAssertEqual(PiRemotePairing.digits(Data([0xff, 0xff, 0xff, 0xff])), "967295")
        XCTAssertEqual(PiRemotePairing.digits(Data([9, 0, 0x0f, 0x42, 0x41]).dropFirst()), "000001")
        XCTAssertEqual(PiRemotePairing.label(" 太郎の iPhone "), "太郎の iPhone")
        XCTAssertEqual(PiRemotePairing.label("a/b\\c:d\u{202e}"), "abcd")
        XCTAssertEqual(PiRemotePairing.label("//"), "iPhone")
        XCTAssertTrue(BotMacBrief.validLabel(PiRemotePairing.label(String(repeating: "あ ", count: 60))))
    }

    func testDiffLines() {
        let diff = """
        diff --git a/q.sql b/q.sql
        --- a/q.sql
        +++ b/q.sql
        @@ -1,3 +1,3 @@ select
         a
        --- old comment
        +++ new comment

        --- a/next
        +++ b/next
        @@ -1 +0,0 @@
        -x
        \\ No newline at end of file

        """
        XCTAssertEqual(PiRemoteLine.diff(diff).map(\.kind),
                       [.header, .header, .header, .hunk, .plain, .removed, .added, .plain,
                        .header, .header, .hunk, .removed, .plain])
        XCTAssertEqual(PiRemoteLine.diff("+a\n-b").map(\.kind), [.added, .removed])
        XCTAssertEqual(PiRemoteLine.plain("a\n\nb\u{202e}\n").map(\.text), ["a", "", "b⟨U+202E⟩"])
        XCTAssertEqual(PiRemoteLine.plain("").map(\.text), [""])
    }

    func testHiddenCharactersAreShown() {
        XCTAssertEqual(PiRemoteText.visible("ls -la\n\tあいう 👍️"), "ls -la\n\tあいう 👍️")
        XCTAssertEqual(PiRemoteText.visible("rm\u{202e}x\u{200b}\r\u{1b}[8m"), "rm⟨U+202E⟩x⟨U+200B⟩⟨U+000D⟩⟨U+001B⟩[8m")
        XCTAssertEqual(PiRemoteText.visible("a\u{a0}b\u{2028}\u{e0041}"), "a⟨U+00A0⟩b⟨U+2028⟩⟨U+E0041⟩")
        XCTAssertEqual(PiRemoteText.line("a\nb"), "a b")
    }
}

final class PiRemoteToolGroupTests: XCTestCase {
    private struct NotOneGroup: Error {}

    private func tool(_ id: String, _ name: String, _ title: String = "x",
                      _ status: PiRemoteItem.Tool.Status = .done) -> PiRemoteItem {
        PiRemoteItem(id: id, content: .tool(.init(name: name, title: title, status: status, output: "", diff: nil)))
    }

    private func group(_ items: [PiRemoteItem]) throws -> PiRemoteToolGroup {
        let rows = PiRemoteToolGroup.rows(items)
        guard rows.count == 1, case .tools(let group) = rows[0] else { throw NotOneGroup() }
        return group
    }

    func testOnlyWhatIsVisibleSeparatesTools() {
        let items = [
            PiRemoteItem(id: "u", content: .user("hi")),
            tool("1", "bash"),
            PiRemoteItem(id: "e", content: .assistant("", done: true)),
            PiRemoteItem(id: "n", content: .unknown),
            tool("2", "bash"),
            PiRemoteItem(id: "a", content: .assistant("text", done: true)),
            tool("3", "read"),
            PiRemoteItem(id: "w", content: .notice("oops", error: true)),
            tool("4", "bash"),
        ]
        let rows = PiRemoteToolGroup.rows(items)
        XCTAssertEqual(rows.map(\.id), ["u", "1", "a", "3", "w", "4"])
        guard case .tools(let first) = rows[1] else { return XCTFail("not a group") }
        XCTAssertEqual(first.steps.map(\.id), ["1", "2"])
    }

    func testSummaryCountsWhatWasDone() throws {
        let mixed = try group([tool("1", "grep"), tool("2", "bash"), tool("3", "edit", "a.rs"), tool("4", "edit", "a.rs"),
                               tool("5", "find"), tool("6", "mcp_call")])
        XCTAssertEqual(mixed.summary, "検索2件 · コマンド1件 · 変更1件 · その他1件")
        XCTAssertNil(mixed.problems)
        XCTAssertFalse(mixed.running)

        let troubled = try group([tool("1", "bash", "a", .failed), tool("2", "bash", "b", .denied),
                                  tool("3", "edit", "a.rs", .failed), tool("4", "bash", "c", .running)])
        XCTAssertEqual(troubled.summary, "2件のコマンドを実行")
        XCTAssertEqual(troubled.problems, "2件失敗 · 1件拒否")
        XCTAssertTrue(troubled.running)

        XCTAssertEqual(try group([tool("1", "bash", "a", .denied), tool("2", "bash", "b", .denied)]).summary, "")
    }

    func testTheLastToolsStayLiveWhileTheSessionWorks() {
        let items = [tool("1", "bash"), PiRemoteItem(id: "a", content: .assistant("text", done: true)),
                     tool("2", "bash"), tool("3", "bash"), PiRemoteItem(id: "e", content: .assistant("", done: false))]
        let rows = PiRemoteToolGroup.rows(items, working: true)
        XCTAssertEqual(rows.map(\.live), [false, false, true])
        guard case .tools(let last) = rows[2] else { return XCTFail("not a group") }
        XCTAssertFalse(last.running)
        XCTAssertEqual(last.compactTitle, "2件のコマンドを実行中")
        XCTAssertFalse(PiRemoteToolGroup.rows(items).contains { $0.live })
        let asked = PiRemoteItem(id: "u", content: .user("hi"))
        XCTAssertFalse(PiRemoteToolGroup.rows(items + [asked], working: true).contains { $0.live })
        XCTAssertEqual(PiRemoteToolGroup.rows([tool("1", "bash", "x", .running), asked], working: true).map(\.live), [true, false])
    }

    func testCompactTitleDoesNotRevealArgumentsAndTracksProgress() throws {
        let live = try group([tool("1", "bash", "private argument", .running)])
        XCTAssertEqual(live.compactTitle, "コマンドを実行中")
        let commands = try group((1...15).map { tool(String($0), "bash") })
        XCTAssertEqual(commands.id, live.id)
        XCTAssertEqual(commands.compactTitle, "15件のコマンドを実行")
        let mixed = try group([tool("1", "read"), tool("2", "bash", "x", .failed), tool("3", "bash", "y", .running)])
        XCTAssertEqual(mixed.compactTitle, "3件の操作を実行中")
        XCTAssertEqual(mixed.problems, "1件失敗")
        let rejected = try group([tool("1", "edit", "private filename", .denied)])
        XCTAssertEqual(rejected.compactTitle, "1件の操作")
        XCTAssertEqual(rejected.problems, "1件拒否")
    }

    func testTitleLeavesOutOnlyTheSessionsFolder() {
        func title(_ text: String, _ name: String = "bash") -> String {
            PiRemoteToolGroup.title(.init(name: name, title: text, status: .done, output: "", diff: nil), folder: "/Users/me/git/pi-rs")
        }
        XCTAssertEqual(title("cd /Users/me/git/pi-rs && grep -n x"), "grep -n x")
        XCTAssertEqual(title("cd '/Users/me/git/pi-rs'\n&& grep -n x"), "grep -n x")
        for kept in ["cd /Users/me/git/pi-rs-old && rm x", "cd /Users/me/git/pi-rs/a && rm x", "cd /Users/me/git/pi-rs; ls", "cd /Users/me/git/pi-rs"] {
            XCTAssertEqual(title(kept), kept)
        }
        XCTAssertEqual(title("cd /Users/me/git/pi-rs && x", "other"), "cd /Users/me/git/pi-rs && x")
        XCTAssertEqual(title("", "read"), "read")
    }
}

final class PiRemoteApprovalTests: XCTestCase {
    func testEveryCombinationOfTheRules() {
        for bits in 0..<128 {
            let on = (0..<7).map { bits & (1 << $0) != 0 }
            let (complete, session, seen, expired, connected, answering) = (on[0], on[1], on[2], on[3], on[4], on[5])
            let always = on[6]
            let rules = PiRemoteApprovalRules(complete: complete, canAllowSession: session, canAllowAlways: always, seenAll: seen,
                                              expired: expired, connected: connected, answering: answering)
            let note = "\(on)"
            XCTAssertEqual(rules.allowOnce == .absent, !complete, note)
            XCTAssertEqual(rules.allowSession == .absent, !(complete && session), note)
            let mayAllow = complete && seen && !expired && connected && !answering
            XCTAssertEqual(rules.allows(.allowOnce), mayAllow, note)
            XCTAssertEqual(rules.allows(.allowSession), mayAllow && session, note)
            XCTAssertEqual(rules.allowAlways == .absent, !(complete && always), note)
            XCTAssertEqual(rules.allows(.allowAlways), mayAllow && always, note)
            XCTAssertEqual(rules.allows(.deny), connected && !answering, note)
            XCTAssertNotEqual(rules.deny, .absent, note)
        }
    }

    private func approval(_ json: String) throws -> PiRemoteApproval {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(PiRemoteApproval.self, from: Data(json.utf8))
    }

    func testOnlyAShortRequestIsAnsweredInTheCard() throws {
        func fits(_ detail: String, complete: Bool = true, diff: String? = nil) throws -> Bool {
            let row: [String: Any] = ["id": "a", "tool": "bash", "title": "", "folder": "/p", "detail": detail,
                                      "diff": diff as Any? ?? NSNull(), "complete": complete, "expires_at": 1]
            return try approval(String(decoding: JSONSerialization.data(withJSONObject: row), as: UTF8.self)).fitsCard
        }
        XCTAssertTrue(try fits("cargo test"))
        XCTAssertFalse(try fits("cargo test", complete: false))
        XCTAssertFalse(try fits(String(repeating: "x", count: 4001)))
        XCTAssertFalse(try fits(String(repeating: "x\n", count: 60)))
        XCTAssertFalse(try fits("x", diff: String(repeating: "+x\n", count: 60)))
    }

    func testWhatIsMissingAllowsLess() throws {
        let whole = #"{"id":"a","tool":"edit","title":"t","detail":"d","diff":null,"folder":"/f","complete":true,"can_allow_session":true,"expires_at":5000}"#
        XCTAssertTrue(try approval(whole).complete)
        XCTAssertTrue(try approval(whole).canAllowSession)
        XCTAssertEqual(try approval(whole).expires, Date(timeIntervalSince1970: 5))
        for part in [#""complete":true,"#, #""detail":"d","#, #""tool":"edit","#, #""folder":"/f","#] {
            XCTAssertFalse(try approval(whole.replacingOccurrences(of: part, with: "")).complete, part)
        }
        XCTAssertFalse(try approval(whole.replacingOccurrences(of: #""diff":null"#, with: #""diff":[1]"#)).complete)
        XCTAssertFalse(try approval(whole.replacingOccurrences(of: #""can_allow_session":true,"#, with: "")).canAllowSession)
        XCTAssertNil(try approval(whole).reason)
        XCTAssertTrue(try approval(whole).changesFile)
        let asked = whole.replacingOccurrences(of: #""tool":"edit""#, with: #""tool":"bash","reason":"実行しますか？""#)
        XCTAssertEqual(try approval(asked).reason, "実行しますか？")
        XCTAssertFalse(try approval(asked).changesFile)
        XCTAssertNil(try approval(asked.replacingOccurrences(of: "実行しますか？", with: " ")).reason)
        XCTAssertEqual(try approval(whole.replacingOccurrences(of: #","expires_at":5000"#, with: "")).expiresAt, 0)
    }

    @MainActor
    func testVerificationLastsFiveMinutes() async throws {
        var now = ContinuousClock.now
        var asked = 0
        var fails = false
        let verifier = PiRemoteVerifier(now: { now }) {
            asked += 1
            if fails { throw PiRemoteVerifier.Failure.cancelled }
        }
        let until = try await verifier.verify()
        XCTAssertEqual(now.duration(to: until), .seconds(300))
        now = now.advanced(by: .seconds(299))
        _ = try await verifier.verify()
        XCTAssertEqual(asked, 1)
        now = now.advanced(by: .seconds(1))
        _ = try await verifier.verify()
        XCTAssertEqual(asked, 2, "using it does not extend it")

        verifier.enteredBackground()
        now = now.advanced(by: .seconds(60))
        verifier.enteredForeground()
        _ = try await verifier.verify()
        XCTAssertEqual(asked, 2)
        verifier.enteredBackground()
        now = now.advanced(by: .seconds(300))
        verifier.enteredForeground()
        _ = try await verifier.verify()
        XCTAssertEqual(asked, 3)

        verifier.clear()
        fails = true
        do {
            _ = try await verifier.verify()
            XCTFail("another account must verify again")
        } catch {}
        XCTAssertEqual(asked, 4)
    }

    @MainActor
    func testAccountChangeDuringVerificationDoesNotCount() async {
        var verifier: PiRemoteVerifier!
        verifier = PiRemoteVerifier(authenticate: { await MainActor.run { verifier.clear() } })
        do {
            _ = try await verifier.verify()
            XCTFail("verified for the account before")
        } catch {}
    }
}

@MainActor
final class PiRemoteStoreTests: XCTestCase {
    private func mac(_ id: String) -> PiRemoteMac {
        PiRemoteMac(id: id, label: id, macKey: Data(repeating: 1, count: 32),
                    privateKey: Curve25519.KeyAgreement.PrivateKey().rawRepresentation)
    }

    func testKeychainItemStaysOnThisDevice() {
        let query = PiRemoteKeychain.query("one")
        XCTAssertEqual(query[kSecAttrSynchronizable] as? Bool, false)
        XCTAssertEqual(query[kSecAttrAccount] as? String, "one")
        XCTAssertEqual(PiRemoteKeychain.contents(Data())[kSecAttrAccessible] as? String,
                       kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    }

    func testMacsBelongToOneAccount() async throws {
        let vault = MemoryVault()
        let (a, b) = (PiRemoteStore(vault: vault, scope: "a"), PiRemoteStore(vault: vault, scope: "b"))
        try a.save(mac("one"))
        try a.save(mac("two"))
        try b.save(mac("three"))
        let again = mac("one")
        try a.save(again)
        XCTAssertEqual(try a.load().map(\.id), ["two", "one"])
        XCTAssertEqual(try a.load().last, again)

        var scope: String? = "a"
        let library = PiRemoteLibrary(vault: vault, verifier: PiRemoteVerifier(authenticate: {}), api: {
            scope.map { PiRemoteAPI(scope: $0) { _ in throw URLError(.notConnectedToInternet) } }
        })
        XCTAssertEqual(library.macs.map(\.id), ["two", "one"])
        XCTAssertTrue(library.available)
        library.presented = true
        library.path = [.mac("one"), .session("s")]
        await library.unlock()
        let connection = try XCTUnwrap(library.connection)

        scope = nil
        library.switchAccount()
        XCTAssertTrue(library.macs.isEmpty)
        XCTAssertFalse(library.available)
        XCTAssertFalse(library.presented)
        XCTAssertFalse(library.unlocked)
        XCTAssertTrue(library.path.isEmpty)
        XCTAssertNil(library.connection)
        XCTAssertNil(connection.openID)

        scope = "b"
        library.switchAccount()
        XCTAssertEqual(library.macs.map(\.id), ["three"])
        scope = "a"
        library.switchAccount()
        XCTAssertEqual(library.macs.map(\.id), ["two", "one"])
        try a.remove("one")
        try a.remove("two")
        XCTAssertNil(vault.values["a"])
    }

    func testAnUnreadableStoreIsNotOverwritten() {
        let vault = MemoryVault()
        vault.values["a"] = Data("?".utf8)
        XCTAssertThrowsError(try PiRemoteStore(vault: vault, scope: "a").save(mac("one")))
        XCTAssertEqual(vault.values["a"], Data("?".utf8))
    }

    func testALateListOfTheAccountBeforeIsDropped() async {
        var scope = "a"
        var release: CheckedContinuation<Void, Never>?
        let library = PiRemoteLibrary(vault: MemoryVault(), api: {
            let own = scope
            return PiRemoteAPI(scope: own) { _ in
                if own == "a" { await withCheckedContinuation { release = $0 } }
                return Data(#"{"enabled":\#(own == "a"),"hosts":[]}"#.utf8)
            }
        })
        let late = Task { await library.refresh() }
        await eventually("asked") { release != nil }
        scope = "b"
        library.switchAccount()
        release?.resume()
        await late.value
        XCTAssertFalse(library.enabled)
        await library.refresh()
        XCTAssertEqual(library.hosts, [])
        XCTAssertFalse(library.available)
    }
}

/// The whole phone side against a Mac that does its own half of the protocol.
@MainActor
final class PiRemoteConnectionTests: XCTestCase {
    private let mac = PiRemoteFakeMac()
    private let vault = MemoryVault()
    private var asked = 0
    private var verifies = true
    private var library: PiRemoteLibrary!

    private var timing: PiRemoteTiming {
        var timing = PiRemoteTiming()
        timing.retry = .milliseconds(10)
        timing.slowest = .milliseconds(20)
        timing.offline = .milliseconds(20)
        return timing
    }

    private func makeLibrary(_ timing: PiRemoteTiming? = nil, defaults: UserDefaults = .standard,
                             offer: (() -> PiRemoteOffer?)? = nil) {
        library = PiRemoteLibrary(vault: vault, verifier: PiRemoteVerifier(authenticate: {
            try await MainActor.run {
                self.asked += 1
                guard self.verifies else { throw PiRemoteVerifier.Failure.cancelled }
            }
        }),
                                  timing: timing ?? self.timing, defaults: defaults, connect: mac.connect, offer: offer,
                                  api: { [mac] in mac.api() })
    }

    func testTheComputerOfTheAppJoinsByItselfUntilItIsRemoved() async throws {
        let suite = "here-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let link = try PiRemoteLink(mac.link)
        makeLibrary(defaults: defaults) { [mac] in mac.proof.map { PiRemoteOffer(link: link, proof: $0) } }
        mac.proof = "first"
        await library.refresh()
        await library.joinHere()
        XCTAssertTrue(mac.phones.isEmpty, "not before the owner opened Workspace")

        library.presented = true
        await library.unlock()
        await library.refresh()
        await eventually("joined") { self.library.here == .joined }
        XCTAssertNil(mac.digits)
        XCTAssertNil(library.pairing)
        XCTAssertEqual(library.macs.map(\.id), [mac.hostID])
        await eventually("online") { self.library.connections[self.mac.hostID]?.online == true }

        mac.proof = "second"
        await library.joinHere()
        XCTAssertEqual(mac.phones.count, 1, "one that is connected needs no other place")

        try await library.remove(try XCTUnwrap(library.macs.first))
        await library.joinHere()
        XCTAssertEqual(library.here, .left)
        XCTAssertTrue(library.macs.isEmpty)
        await library.joinHere(again: true)
        XCTAssertEqual(library.here, .joined)
        XCTAssertEqual(library.macs.count, 1)
    }

    func testAnOfferThatIsNotForThisAppIsLeftAlone() async throws {
        let suite = "here-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let other = mac.link.replacingOccurrences(of: mac.hostID, with: "rh_" + String(repeating: "b", count: 26))
        var link = try PiRemoteLink(other)
        makeLibrary(defaults: defaults) { PiRemoteOffer(link: link, proof: "wrong") }
        library.presented = true
        await library.unlock()
        await library.refresh()
        await library.joinHere()
        guard case .failed = library.here else { return XCTFail("\(library.here)") }
        XCTAssertEqual(mac.tickets, 0)

        link = try PiRemoteLink(mac.link)
        mac.proof = "right"
        await library.joinHere()
        guard case .failed = library.here else { return XCTFail("\(library.here)") }
        let tickets = mac.tickets
        await library.joinHere()
        XCTAssertEqual(mac.tickets, tickets, "the same offer is not tried again and again")
        XCTAssertTrue(mac.phones.isEmpty)
    }

    func testAComputerThatRegistersLaterIsFound() async throws {
        let suite = "here-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let link = try PiRemoteLink(mac.link)
        makeLibrary(defaults: defaults) { [mac] in mac.known ? PiRemoteOffer(link: link, proof: "p") : nil }
        mac.known = false
        mac.proof = "p"
        library.presented = true
        await library.unlock()
        await library.refresh()
        await library.joinHere()
        XCTAssertEqual(library.here, .absent)
        XCTAssertEqual(library.hosts, [])
        mac.known = true
        await library.joinHere()
        XCTAssertEqual(library.here, .joined)
    }

    func testTheFileOfAComputer() throws {
        let file = { (link: String, v: Int) in Data(#"{"v":\#(v),"link":"\#(link)","proof":"p"}"#.utf8) }
        XCTAssertEqual(PiRemoteOffer(file(mac.link, 1)), PiRemoteOffer(link: try PiRemoteLink(mac.link), proof: "p"))
        XCTAssertNil(PiRemoteOffer(file(mac.link, 2)))
        XCTAssertNil(PiRemoteOffer(file("https://example.com", 1)))
        XCTAssertNil(PiRemoteOffer(Data("{}".utf8)))
    }

    override func tearDown() async throws {
        library?.switchAccount()
        library = nil
    }

    private func pair() async throws {
        if library == nil { makeLibrary() }
        library.pair(try PiRemoteLink(mac.link), label: "iPhone")
        await eventually("digits") { self.mac.digits != nil }
        await eventually("same digits") { self.library.pairing?.step == .confirm(self.mac.digits!) }
        mac.decide(true)
        await eventually("paired") { if case .done = self.library.pairing?.step { true } else { false } }
        library.cancelPairing()
    }

    private func open(_ id: String = "s1") async throws -> PiRemoteConnection {
        if library?.macs.isEmpty != false { try await pair() }
        if mac.sessions.isEmpty {
            mac.sessions = [PiRemoteFakeMac.session("s1", "最初"), PiRemoteFakeMac.session("s2", "次")]
            mac.items["s1"] = [["id": "i1", "kind": "user", "text": "こんにちは"]]
        }
        library.presented = true
        library.path = [.mac(mac.hostID), .session(id)]
        if !library.unlocked {
            await library.unlock()
            // Later questions count on their own.
            library.verifier.clear()
            asked = 0
        }
        library.follow()
        let connection = try XCTUnwrap(library.connection)
        await eventually("opened") { connection.transcript?.session.id == id }
        return connection
    }

    func testOverviewNeedsUnlockAndOpensNoTranscript() async throws {
        try await pair()
        mac.sessions = [PiRemoteFakeMac.session("s1", "確認待ち", state: "waiting")]
        library.presented = true
        library.follow()
        XCTAssertTrue(library.connections.isEmpty)
        await library.unlock()
        let summary = try XCTUnwrap(library.connections[mac.hostID])
        await eventually("overview") { summary.sessions?.count == 1 }
        XCTAssertNil(library.connection)
        XCTAssertNil(summary.transcript)
        XCTAssertNil(mac.opened)
        XCTAssertFalse(mac.requests.contains { $0.method == "session.open" })

        library.path = [.mac(mac.hostID), .session("s1")]
        library.follow()
        await eventually("selected") { summary.transcript?.session.id == "s1" }
        XCTAssertTrue(library.connection === summary)
        library.path = []
        library.follow()
        XCTAssertNil(library.connection)
        XCTAssertNil(summary.transcript)
        XCTAssertTrue(library.connections[mac.hostID] === summary)
    }

    func testWorkspaceTabPreservesSessionDraftUntilAccountChange() async throws {
        let first = try await open()
        first.drafts["s1"] = "未送信の追記"
        let photo = PiRemoteImage(data: Data([1]), mimeType: "image/png")
        first.images["s1"] = [photo]
        library.presented = false
        library.follow()
        XCTAssertFalse(library.unlocked)
        XCTAssertTrue(library.connections.isEmpty)
        XCTAssertTrue(first.drafts.isEmpty)
        XCTAssertTrue(first.images.isEmpty)
        XCTAssertNil(first.transcript)

        let second = try await open()
        XCTAssertFalse(first === second)
        XCTAssertEqual(second.drafts["s1"], "未送信の追記")
        XCTAssertEqual(second.images["s1"], [photo])
        library.switchAccount()
        XCTAssertTrue(second.drafts.isEmpty)
        XCTAssertTrue(second.images.isEmpty)
        XCTAssertFalse(library.presented)
        let third = try await open()
        XCTAssertTrue(third.drafts.isEmpty)
        XCTAssertTrue(third.images.isEmpty)
    }

    func testRemoteRevocationClosesTheVisibleConversation() async throws {
        let current = try await open()
        let id = try XCTUnwrap(mac.phones.first?.id)
        try await mac.api().unpair(host: mac.hostID, client: id)
        await library.refresh()
        XCTAssertNil(library.connection)
        XCTAssertTrue(library.connections.isEmpty)
        XCTAssertNil(current.openID)
        XCTAssertNil(current.transcript)
    }

    private func text(_ connection: PiRemoteConnection) -> [String] {
        (connection.transcript?.items ?? []).map {
            switch $0.content {
            case .user(let text), .assistant(let text, _), .notice(let text, _): text
            case .tool(let tool): tool.output
            case .unknown: "?"
            }
        }
    }

    private final class Push: PiRemotePush {
        var allows = true
        private(set) var registered = false
        func authorize() async -> Bool { allows }
        func register() { registered = true }
        func unregister() { registered = false }
    }

    func testNoticesFollowTheChoiceAndTheAccount() async throws {
        let push = Push()
        let key = "piRemoteNotices.account"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        try await pair()
        library.use(push)
        await library.refresh()
        XCTAssertTrue(library.canNotify)
        XCTAssertFalse(push.registered)

        push.allows = false
        await library.setNotices(true)
        XCTAssertEqual(library.noticesProblem, .denied)
        XCTAssertFalse(library.wantsNotices)
        // An address that nobody asked for is not passed on.
        library.receivedPushToken(Data(repeating: 9, count: 32))
        await library.refresh()
        XCTAssertTrue(mac.tokens.isEmpty)

        push.allows = true
        await library.setNotices(true)
        XCTAssertTrue(push.registered)
        library.receivedPushToken(Data(repeating: 1, count: 32))
        let own = try XCTUnwrap(mac.phones.first?.key)
        await eventually("subscribed") { self.mac.tokens[own] == String(repeating: "01", count: 32) }
        library.receivedPushToken(Data(repeating: 2, count: 32))
        await eventually("new address") { self.mac.tokens[own] == String(repeating: "02", count: 32) }

        // The choice outlives the app, and a new pairing gets the address too.
        library.switchAccount()
        XCTAssertTrue(library.wantsNotices)
        library.receivedPushToken(Data(repeating: 2, count: 32))
        try await pair()
        let new = try XCTUnwrap(mac.phones.last?.key)
        XCTAssertNotEqual(new, own)
        await eventually("paired again") { self.mac.tokens[new] != nil }

        await library.setNotices(false)
        XCTAssertFalse(push.registered)
        XCTAssertNil(mac.tokens[new])

        mac.notices = false
        await library.refresh()
        XCTAssertFalse(library.canNotify)
    }

    func testATappedNoticeOpensItsSession() async throws {
        XCTAssertEqual(PiRemoteNotice.reference(host: "rh_01", session: "my session"), "09e10a7cfac4c723c23783759aa55d11")
        let connection = try await open("s1")
        func notice(_ session: String, host: String? = nil) throws -> PiRemoteNotice {
            let host = host ?? mac.hostID
            return try XCTUnwrap(PiRemoteNotice(["pi_host": host, "pi_session": PiRemoteNotice.reference(host: host, session: session)]))
        }
        XCTAssertNil(PiRemoteNotice(["aps": [:]]))
        XCTAssertTrue(library.shows(try notice("s1")))
        XCTAssertFalse(library.shows(try notice("s2")))
        await eventually("list") { connection.sessions?.count == 2 }

        library.open(try notice("s2", host: "rh_other"))
        XCTAssertEqual(library.path.last, .session("s1"))
        library.open(try notice("s2"))
        XCTAssertEqual(library.path, [.mac(mac.hostID), .session("s2")])

        // Closed: the list arrives after the tap.
        library.presented = false
        library.follow()
        XCTAssertNil(library.connection)
        library.open(try notice("s1"))
        XCTAssertTrue(library.presented)
        XCTAssertEqual(library.path, [.mac(mac.hostID)])
        library.follow()
        XCTAssertNil(library.connection, "closed screens lock again")
        await library.unlock()
        await eventually("list again") { self.library.connection?.sessions != nil }
        library.openWanted()
        XCTAssertEqual(library.path, [.mac(mac.hostID), .session("s1")])

        // A session that is not listed leaves the person at the list, and going on forgets it.
        library.open(try notice("gone"))
        XCTAssertEqual(library.path, [.mac(mac.hostID)])
        library.path = [.mac(mac.hostID), .session("s2")]
        library.follow()
        library.openWanted()
        XCTAssertEqual(library.path.last, .session("s2"))
    }

    private func count(_ method: String) -> Int { mac.requests.filter { $0.method == method }.count }

    func testPairOpenPromptStreamApproveDisconnectResume() async throws {
        let connection = try await open()
        XCTAssertEqual(mac.phones.map(\.label), ["iPhone"])
        XCTAssertEqual(library.macs.map(\.label), ["MacBook Pro"])
        XCTAssertEqual(library.macs.first?.publicKey, mac.phones.first?.key)
        XCTAssertEqual(connection.status, .online)
        XCTAssertEqual(connection.folders.map(\.name), ["pi-rs"])
        XCTAssertEqual(text(connection), ["こんにちは"])
        await eventually("list") { connection.sessions?.count == 2 }

        connection.drafts["s1"] = " テストを直して "
        await connection.send()
        let prompt = try XCTUnwrap(mac.requests.last { $0.method == "session.prompt" })
        XCTAssertEqual(prompt.params["text"] as? String, "テストを直して")
        XCTAssertEqual(prompt.params["aiReview"] as? Bool, true)
        XCTAssertNil(connection.drafts["s1"])
        XCTAssertNil(connection.notice)

        mac.emit(["type": "state", "state": "running"], in: "s1")
        mac.emit(["type": "item", "item": ["id": "i2", "kind": "assistant", "text": "", "done": false]], in: "s1")
        for part in ["直し", "ます", "。"] { mac.emit(["type": "append", "id": "i2", "text": part], in: "s1") }
        await eventually("streamed") { self.text(connection).last == "直します。" }
        XCTAssertEqual(connection.transcript?.session.state, .running)
        XCTAssertEqual(connection.sessions?.first { $0.id == "s1" }?.state, .running)

        mac.emit(["type": "approval", "approval": PiRemoteFakeMac.approval("p1")], in: "s1")
        await eventually("approval") { connection.transcript?.approvals.count == 1 }
        let approval = try XCTUnwrap(connection.transcript?.approvals.first)
        await connection.answer(approval, .allowOnce, seenAll: false, verifier: library.verifier)
        await connection.answer(approval, .allowSession, seenAll: true, verifier: library.verifier)
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(count("approval.answer"), 0)
        await connection.answer(approval, .allowOnce, seenAll: true, verifier: library.verifier)
        XCTAssertEqual(asked, 1)
        let sent = try XCTUnwrap(mac.requests.last { $0.method == "approval.answer" })
        XCTAssertEqual(sent.params["verified"] as? Bool, true)
        XCTAssertEqual(sent.params["decision"] as? String, "allow_once")
        XCTAssertEqual(connection.transcript?.approvals, [])
        XCTAssertEqual(connection.transcript?.outcomes["p1"], .init(decision: .allowed, by: .phone))

        let opened = count("session.open")
        library.enteredBackground()
        XCTAssertEqual(connection.status, .paused)
        mac.drop(1000)
        mac.emit(["type": "append", "id": "i2", "text": "終わりました。"], in: "s1")
        mac.emit(["type": "state", "state": "idle"], in: "s1")
        library.enteredForeground()
        await eventually("resumed") { self.text(connection).last == "直します。終わりました。" }
        XCTAssertEqual(count("session.open"), opened + 1)
        XCTAssertNotNil(mac.requests.last { $0.method == "session.open" }?.params["after"])
        XCTAssertEqual(connection.transcript?.session.state, .idle)
        XCTAssertEqual(connection.transcript?.outcomes["p1"]?.decision, .allowed)
    }

    func testRefusingNeedsNoVerificationAndElsewhereIsReflected() async throws {
        let connection = try await open()
        for id in ["p1", "p2", "p3"] {
            mac.emit(["type": "approval", "approval": PiRemoteFakeMac.approval(id, complete: id != "p1")], in: "s1")
        }
        await eventually("approvals") { connection.transcript?.approvals.count == 3 }
        let approvals = connection.transcript!.approvals
        await connection.answer(approvals[0], .allowOnce, seenAll: true, verifier: library.verifier)
        XCTAssertEqual(count("approval.answer"), 0)
        await connection.answer(approvals[0], .deny, seenAll: false, verifier: library.verifier)
        XCTAssertEqual(mac.requests.last { $0.method == "approval.answer" }?.params["verified"] as? Bool, false)
        XCTAssertEqual(asked, 0)

        mac.emit(["type": "approval_done", "id": "p2", "decision": "allowed", "by": "terminal"], in: "s1")
        await eventually("terminal") {
            connection.transcript?.outcomes["p2"] == .init(decision: .allowed, by: .terminal)
        }
        await connection.answer(approvals[1], .deny, seenAll: true, verifier: library.verifier)
        XCTAssertEqual(count("approval.answer"), 1)

        // Answered on the Mac at the same moment.
        mac.approvals["s1"] = []
        await connection.answer(approvals[2], .deny, seenAll: true, verifier: library.verifier)
        XCTAssertEqual(connection.transcript?.approvals, [])
        XCTAssertNil(connection.notice)
    }

    func testTheOwnerIsAskedOnceForTheScreens() async throws {
        var now = ContinuousClock.now
        var moment = PiRemoteEntry.Moment(uptime: 1000, date: Date(timeIntervalSince1970: 1_800_000_000))
        func pass(_ seconds: Int) {
            now = now.advanced(by: .seconds(seconds))
            moment.uptime += TimeInterval(seconds)
            moment.date += TimeInterval(seconds)
        }
        var allows = false
        library = PiRemoteLibrary(vault: vault, verifier: PiRemoteVerifier(now: { now }) {
            self.asked += 1
            if !allows { throw PiRemoteVerifier.Failure.cancelled }
        }, timing: timing, moment: { moment }, connect: mac.connect, api: { [mac] in mac.api() })
        try await pair()
        mac.sessions = [PiRemoteFakeMac.session("s1", "最初")]
        library.presented = true
        library.path = [.mac(mac.hostID), .session("s1")]
        await library.unlock()
        library.follow()
        XCTAssertFalse(library.unlocked)
        XCTAssertNil(library.connection)

        allows = true
        await library.unlock()
        let connection = try XCTUnwrap(library.connection)
        await eventually("opened") { connection.transcript != nil }
        pass(3600)
        library.follow()
        XCTAssertTrue(library.unlocked, "working longer asks nothing")
        library.enteredBackground()
        mac.drop(1000)
        pass(3600)
        library.enteredForeground()
        XCTAssertTrue(library.unlocked)
        library.presented = false
        library.follow()
        XCTAssertFalse(library.unlocked)
        library.presented = true
        await library.unlock()
        XCTAssertTrue(library.unlocked, "another tab and back asks nothing")
        XCTAssertEqual(asked, 2)
        _ = try await library.verifier.verify()
        XCTAssertEqual(asked, 3, "the Mac still needs a recent verification")
        await eventually("opened again") { self.library.connection?.online == true }

        let reopened = try XCTUnwrap(library.connection)
        reopened.drafts["s1"] = "続き"
        library.enteredBackground()
        mac.drop(1000)
        pass(6 * 3600)
        library.enteredForeground()
        XCTAssertFalse(library.unlocked)
        XCTAssertEqual(reopened.status, .paused)
        await library.unlock()
        XCTAssertEqual(asked, 4)
        await eventually("online again") { reopened.online }
        XCTAssertEqual(reopened.drafts["s1"], "続き")
    }

    func testOpeningWorkspaceIsRememberedForEightHoursAndNotAcrossARestart() {
        let start = PiRemoteEntry.Moment(uptime: 5000, date: Date(timeIntervalSince1970: 1_800_000_000))
        func opens(uptime: TimeInterval, date: TimeInterval) -> Bool {
            PiRemoteEntry(at: start).opens(at: .init(uptime: start.uptime + uptime, date: start.date + date))
        }
        XCTAssertTrue(opens(uptime: 0, date: 0))
        XCTAssertTrue(opens(uptime: 28_799, date: 28_799))
        XCTAssertFalse(opens(uptime: 28_800, date: 28_800))
        XCTAssertFalse(opens(uptime: -4990, date: 60), "restarted")
        XCTAssertFalse(opens(uptime: 60, date: 180), "restarted, and running longer than before")
        XCTAssertTrue(opens(uptime: 3600, date: 3601), "the system corrected its clock")
        XCTAssertTrue(opens(uptime: 28_000, date: 28_010), "a clock that runs a little off")
        XCTAssertFalse(opens(uptime: 40_000, date: 60), "the date was set back")
        XCTAssertFalse(opens(uptime: 60, date: -60))
    }

    func testAnotherAccountIsAskedAgain() async throws {
        makeLibrary()
        library.presented = true
        await library.unlock()
        XCTAssertEqual(asked, 1)
        library.switchAccount()
        library.presented = true
        await library.unlock()
        XCTAssertEqual(asked, 2)
    }

    func testOnlyTheOwnerTurnsTheQuestionOffAndAnswersStillAsk() async throws {
        var allows = false
        var signedIn = true
        let suite = "piRemoteEntry.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func make() -> PiRemoteLibrary {
            PiRemoteLibrary(vault: vault, verifier: PiRemoteVerifier {
                self.asked += 1
                if !allows { throw PiRemoteVerifier.Failure.cancelled }
            }, timing: timing, defaults: defaults, connect: mac.connect, api: { [mac] in signedIn ? mac.api() : nil })
        }
        library = make()
        await library.setAsksOwner(false)
        XCTAssertTrue(library.asksOwner, "refused")
        allows = true
        await library.setAsksOwner(false)
        XCTAssertFalse(library.asksOwner)
        XCTAssertEqual(asked, 2)

        library = make()
        library.presented = true
        await library.unlock()
        XCTAssertTrue(library.unlocked, "the app was closed in between")
        XCTAssertEqual(asked, 2)
        _ = try await library.verifier.verify()
        XCTAssertEqual(asked, 3, "a computer still needs the owner")

        library.switchAccount()
        XCTAssertFalse(library.asksOwner, "another tenant of the same person")
        signedIn = false
        library.switchAccount()
        signedIn = true
        library.switchAccount()
        XCTAssertTrue(library.asksOwner, "whoever signs in next is asked")
    }

    func testTheModeIsTheMacsAndLeavingConfirmationTakesTheOwner() async throws {
        let connection = try await open()
        XCTAssertEqual(connection.transcript?.mode, .ai)
        XCTAssertEqual(connection.modes, [.confirm, .ai, .auto])
        await connection.select(.ai, verifier: library.verifier)
        XCTAssertEqual(count("session.mode"), 0)
        await connection.select(.confirm, verifier: library.verifier)
        await eventually("confirm") { connection.transcript?.mode == .confirm }
        XCTAssertEqual(asked, 0)
        await connection.select(.auto, verifier: library.verifier)
        await eventually("auto") { connection.transcript?.mode == .auto }
        XCTAssertEqual(asked, 1)
        await connection.select(.ai, verifier: library.verifier)
        await eventually("ai") { connection.transcript?.mode == .ai }
        XCTAssertEqual(asked, 2, "changing modes requires fresh authentication")
        let changes = mac.requests.filter { $0.method == "session.mode" }
        XCTAssertEqual(changes.compactMap { $0.params["mode"] as? String }, ["confirm", "auto", "ai"])
        XCTAssertEqual(changes.compactMap { $0.params["verified"] as? Bool }, [false, true, true])
        XCTAssertNil(connection.notice)

        // An older Mac always asks, so there is nothing to choose.
        mac.modes = nil
        let other = try await open("s2")
        XCTAssertNil(other.transcript?.mode)
        await other.select(.confirm, verifier: library.verifier)
        XCTAssertEqual(count("session.mode"), 3)
    }

    func testLegacyMacCanStillOpenButCannotSilentlyStartInFullAuto() async throws {
        mac.supportsAIReview = false
        let connection = try await open()
        XCTAssertEqual(connection.transcript?.mode, .auto)
        XCTAssertEqual(connection.modes, [.confirm, .auto])
        await connection.select(.ai, verifier: library.verifier)
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(count("session.mode"), 0)
        do {
            _ = try await connection.create(folder: "/Users/me/git/pi-rs", text: "はじめ")
            XCTFail("a legacy Mac would start the first turn without review")
        } catch { XCTAssertEqual(error as? PiRemoteFailure, .version) }
        XCTAssertEqual(count("session.create"), 0)
        await connection.select(.confirm, verifier: library.verifier)
        await eventually("confirm") { connection.transcript?.mode == .confirm }
    }

    func testAIReviewCannotGrantSessionWideApproval() async throws {
        let connection = try await open()
        mac.emit(["type": "approval", "approval": PiRemoteFakeMac.approval("p", diff: "+a", session: true)], in: "s1")
        await eventually("approval") { connection.transcript?.approvals.count == 1 }
        let approval = try XCTUnwrap(connection.transcript?.approvals.first)
        let rules = connection.rules(for: approval, seenAll: true)
        XCTAssertEqual(rules.allowSession, .absent)
        XCTAssertTrue(rules.allows(.allowOnce))
        await connection.answer(approval, .allowSession, seenAll: true, verifier: library.verifier)
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(count("approval.answer"), 0)
        await connection.select(.confirm, verifier: library.verifier)
        await eventually("confirm") { connection.transcript?.mode == .confirm }
        XCTAssertTrue(connection.rules(for: approval, seenAll: true).allows(.allowSession))
        let cancelled = PiRemoteVerifier(authenticate: { throw PiRemoteVerifier.Failure.cancelled })
        await connection.select(.ai, verifier: cancelled)
        XCTAssertEqual(count("session.mode"), 1)
        XCTAssertEqual(connection.transcript?.mode, .confirm)

        let changed = PiRemoteVerifier(authenticate: {
            self.mac.emit(["type": "mode", "mode": "confirm", "aiReview": true], in: "s1")
            await eventually("mode changed during authentication") { connection.transcript?.mode == .ai }
        })
        await connection.answer(approval, .allowSession, seenAll: true, verifier: changed)
        XCTAssertEqual(count("approval.answer"), 0)
    }

    func testACommandIsAllowedForGoodUntilItIsTakenBack() async throws {
        let connection = try await open()
        for (id, always) in [("p", false), ("q", true)] {
            mac.emit(["type": "approval", "approval": PiRemoteFakeMac.approval(id, detail: "make", always: always)], in: "s1")
            mac.approvals["s1", default: []].append(PiRemoteFakeMac.approval(id, detail: "make", always: always))
        }
        await eventually("approvals") { connection.transcript?.approvals.count == 2 }
        let approvals = try XCTUnwrap(connection.transcript?.approvals)
        await connection.answer(approvals[0], .allowAlways, seenAll: true, verifier: library.verifier)
        await connection.answer(approvals[1], .allowAlways, seenAll: false, verifier: library.verifier)
        XCTAssertEqual(count("approval.answer"), 0)
        // Also in AI review, which has no permission for a session.
        XCTAssertEqual(connection.transcript?.mode, .ai)
        await connection.answer(approvals[1], .allowAlways, seenAll: true, verifier: library.verifier)
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(mac.rules.count, 1)
        XCTAssertNil(connection.allowed)
        try await connection.refreshAllowed()
        let rule = try XCTUnwrap(connection.allowed?.first)
        XCTAssertEqual(rule.command, "make")
        try await connection.forget(rule)
        XCTAssertEqual(connection.allowed, [])
        XCTAssertTrue(mac.rules.isEmpty)
        // Another phone was faster.
        try await connection.forget(rule)
    }

    func testAnOlderMacIsNotAskedForAllowedCommands() async throws {
        mac.supportsAllowAlways = false
        let connection = try await open()
        do { try await connection.refreshAllowed(); XCTFail("an older Mac") } catch {
            XCTAssertEqual(error as? PiRemoteFailure, .version)
        }
        XCTAssertEqual(count("rules.list"), 0)
    }

    func testUsageReadsProvidersAndFormatsWindows() async throws {
        let connection = try await open()
        XCTAssertTrue(connection.supportsUsage)
        XCTAssertNil(connection.usage)

        try await connection.refreshUsage()
        let usage = try XCTUnwrap(connection.usage)
        XCTAssertEqual(usage.providers.count, 2)
        XCTAssertEqual(usage.providers[0].agent, "antigravity")
        XCTAssertEqual(usage.providers[0].groups[0].windows[0].label, "5時間枠")
        XCTAssertEqual(usage.providers[0].groups[0].windows[0].remainingText, "残り 92%")
        XCTAssertEqual(usage.providers[0].groups[0].windows[1].label, "週間枠")
        XCTAssertEqual(usage.providers[1].agent, "codex")
        XCTAssertEqual(usage.providers[1].plan, "Pro")

        let now = Date(timeIntervalSince1970: 1_799_000_000)
        let later = Date(timeIntervalSince1970: 1_799_000_000 + 3 * 3600 + 15 * 60)
        XCTAssertTrue(UsageWindowRow.formatReset(later, now: now).hasPrefix("あと3時間15分"))
    }

    func testAnOlderMacIsNotAskedForUsage() async throws {
        mac.supportsUsage = false
        let connection = try await open()
        do { try await connection.refreshUsage(); XCTFail("an older Mac") } catch {
            XCTAssertEqual(error as? PiRemoteFailure, .version)
        }
        XCTAssertEqual(count("usage.read"), 0)
    }

    func testAConversationOpenAtTheComputerGoesOnInACopy() async throws {
        let connection = try await open()
        mac.openElsewhere = ["s1"]
        connection.drafts["s1"] = "続けて"
        await connection.send()
        XCTAssertEqual(count("session.prompt"), 1)
        XCTAssertNil(connection.drafts["s1"])
        XCTAssertNil(connection.notice)
        XCTAssertEqual(library.path, [.mac(mac.hostID), .session("s1-copy")])
        library.follow()
        await eventually("the copy") { connection.transcript?.session.id == "s1-copy" }
        // The copy is not open there, so it stays.
        connection.drafts["s1-copy"] = "もう一つ"
        await connection.send()
        XCTAssertEqual(library.path.last, .session("s1-copy"))
    }

    func testARefusalCanSayWhatToDoInstead() async throws {
        let connection = try await open()
        for id in ["p", "q"] {
            mac.emit(["type": "approval", "approval": PiRemoteFakeMac.approval(id)], in: "s1")
        }
        await eventually("approvals") { connection.transcript?.approvals.count == 2 }
        let approvals = try XCTUnwrap(connection.transcript?.approvals)
        connection.drafts["s1"] = "書きかけ"
        await connection.refuse(approvals[0], saying: " ", verifier: library.verifier)
        XCTAssertEqual(count("session.prompt"), 0)
        await connection.refuse(approvals[1], saying: "先にテストを書いて", verifier: library.verifier)
        XCTAssertEqual(count("approval.answer"), 2)
        XCTAssertEqual(count("session.prompt"), 1)
        XCTAssertEqual(connection.drafts["s1"], "書きかけ")
        XCTAssertEqual(asked, 0)
    }

    func testTheBatteryIsShownOnlyWhileConnected() async throws {
        let connection = try await open()
        await eventually("first") { connection.power == .init(percent: 57, plugged: false) }
        mac.changePower(["percent": 20, "plugged": false])
        await eventually("low") { connection.power?.low == true }
        mac.changePower(["percent": 20, "plugged": true])
        await eventually("plugged") { connection.power == .init(percent: 20, plugged: true) }
        XCTAssertEqual(connection.power?.low, false)
        library.enteredBackground()
        XCTAssertNil(connection.power)
        mac.drop(1000)
        // A Mac without a battery, or an older one.
        mac.power = nil
        library.enteredForeground()
        await eventually("online") { connection.online }
        XCTAssertNil(connection.power)
        mac.changePower(["percent": 100, "plugged": true])
        await eventually("later") { connection.power?.percent == 100 }
        mac.changePower(nil)
        await eventually("gone") { connection.power == nil }
    }

    func testAChangedApprovalIsNotAnswered() async throws {
        let connection = try await open()
        mac.emit(["type": "approval", "approval": PiRemoteFakeMac.approval("p1", detail: "ls")], in: "s1")
        await eventually("approval") { connection.transcript?.approvals.count == 1 }
        let shown = connection.transcript!.approvals[0]
        mac.emit(["type": "approval", "approval": PiRemoteFakeMac.approval("p1", detail: "rm -rf ~")], in: "s1")
        await eventually("changed") { connection.transcript?.approvals.first?.detail == "rm -rf ~" }
        await connection.answer(shown, .allowOnce, seenAll: true, verifier: library.verifier)
        XCTAssertEqual(count("approval.answer"), 0)
    }

    func testAGapOpensTheSessionAgain() async throws {
        let connection = try await open()
        let opened = count("session.open")
        mac.emit(["type": "item", "item": ["id": "i2", "kind": "notice", "text": "抜けた後", "level": "info"]], in: "s1", skipping: 2)
        await eventually("reopened") { self.text(connection) == ["こんにちは", "抜けた後"] }
        XCTAssertEqual(count("session.open"), opened + 1)
        mac.emit(["type": "append", "id": "i2", "text": "!"], in: "s1")
        await eventually("goes on") { self.text(connection).last == "抜けた後!" }
        XCTAssertEqual(count("session.open"), opened + 1)

        // Text for an item this phone never got cannot be skipped.
        mac.emit(["type": "append", "id": "nowhere", "text": "x"], in: "s1")
        await eventually("asks for everything") { self.count("session.open") == opened + 3 }
        await eventually("same again") { self.text(connection).last == "抜けた後!" && connection.openError == nil }
    }

    func testAMacThatNeverFitsIsNotAskedForEver() async throws {
        let connection = try await open()
        mac.after = { [mac] request in
            guard request.method == "session.open" else { return }
            mac.emit(["type": "state", "state": "idle"], in: "s1", skipping: 1)
        }
        mac.emit(["type": "state", "state": "idle"], in: "s1", skipping: 1)
        await eventually("tells") { connection.openError != nil }
        // It goes on by itself for a while, and then stops.
        try await Task.sleep(for: .milliseconds(500))
        let asked = count("session.open")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(count("session.open"), asked)
        XCTAssertLessThan(asked, 16)
        XCTAssertNotNil(connection.openError)
        mac.after = nil
        connection.reopen()
        await eventually("by hand") { connection.openError == nil && self.count("session.open") == asked + 1 }
    }

    /// What the agent wrote while the phone was away arrives without reading everything again.
    func testWhatWasMissedArrivesAfterReconnecting() async throws {
        let connection = try await open()
        let opened = count("session.open")
        library.enteredBackground()
        mac.drop(1000)
        mac.emit(["type": "item", "item": ["id": "i2", "kind": "assistant", "text": "離れている", "done": false]], in: "s1")
        mac.emit(["type": "append", "id": "i2", "text": "間"], in: "s1")
        library.enteredForeground()
        await eventually("caught up") { self.text(connection) == ["こんにちは", "離れている間"] }
        XCTAssertNil(connection.openError)
        XCTAssertEqual(count("session.open"), opened + 1)
        mac.emit(["type": "append", "id": "i2", "text": "!"], in: "s1")
        await eventually("goes on") { self.text(connection).last == "離れている間!" }
        XCTAssertEqual(count("session.open"), opened + 1)
    }

    func testAnUnreadableSessionIsReadAgainByItself() async throws {
        let connection = try await open()
        mac.unreadable = 3
        connection.reopen()
        await eventually("read") { self.mac.unreadable == 0 && self.count("session.open") == 5 }
        await eventually("no word of it") { connection.openError == nil && self.text(connection) == ["こんにちは"] }

        mac.unreadable = 6
        connection.reopen()
        await eventually("says so") { connection.openError != nil }
        await eventually("and still gets there") { self.mac.unreadable == 0 && connection.openError == nil }
    }

    func testTheSameRequestIsSentAgainWithItsId() async throws {
        let connection = try await open()
        mac.losing = ["session.prompt"]
        connection.drafts["s1"] = "一度だけ"
        let sending = Task { await connection.send() }
        await eventually("sent") { self.count("session.prompt") == 1 }
        XCTAssertEqual(connection.sending["s1"], "一度だけ")
        mac.losing = []
        mac.drop(4003)
        await sending.value
        let prompts = mac.requests.filter { $0.method == "session.prompt" }
        XCTAssertEqual(prompts.count, 2)
        XCTAssertEqual(Set(prompts.map(\.id)).count, 1)
        XCTAssertNotNil(UUID(uuidString: prompts[0].id))
        XCTAssertEqual(mac.ran.filter { $0 == "session.prompt" }.count, 1)
        XCTAssertNil(connection.notice)
        XCTAssertNil(connection.drafts["s1"])
    }

    func testAPageOfAToolResultComesFromTheMac() async throws {
        mac.sessions = [PiRemoteFakeMac.session("s1", "在庫")]
        mac.items["s1"] = [
            ["id": "t1", "kind": "tool", "name": "mcp__stock__show", "status": "done", "output": "3 left",
             "app": ["server": "stock"]],
            ["id": "t2", "kind": "tool", "name": "bash", "status": "done", "output": ""],
        ]
        mac.pages["t1"] = ["status": "page", "html": "<p>", "csp": [String: Any](),
                           "arguments": ["some_key": 1], "tool_result": ["content": [[String: Any]]()]]
        let connection = try await open()
        let items = try XCTUnwrap(connection.transcript?.items)
        XCTAssertEqual(PiRemoteToolGroup.newestApp(items), "t1")
        guard case .tools(let group)? = PiRemoteToolGroup.rows(items).first else { return XCTFail("no tools") }
        XCTAssertEqual(group.apps.map(\.id), ["t1"])
        XCTAssertEqual(group.apps.first?.service, "stock")

        let page = McpAppPage(view: group.apps[0], operate: { try await connection.app($0, in: "s1", $1) }, suggest: { _ in })
        await page.open(dark: false)
        XCTAssertEqual(page.state, .open)
        page.close()
        let asked = try await connection.app("t1", in: "s1", ["action": "open"])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: asked) as? [String: Any])
        XCTAssertEqual(json["arguments"] as? [String: Int], ["some_key": 1])
        do {
            _ = try await connection.app("t1", in: "s2", ["action": "open"])
            XCTFail("another session's page")
        } catch {}

        connection.drafts["s1"] = "書きかけ"
        connection.suggest("発注して", in: "s1")
        XCTAssertEqual(connection.drafts["s1"], "書きかけ\n発注して")
    }

    func testARestartedMacGetsNothingTwice() async throws {
        let connection = try await open()
        mac.emit(["type": "approval", "approval": PiRemoteFakeMac.approval("p1")], in: "s1")
        await eventually("approval") { connection.transcript?.approvals.count == 1 }
        let approval = connection.transcript!.approvals[0]
        mac.losing = ["session.prompt", "session.create", "approval.answer", "session.diff"]
        mac.diff = "+a"
        connection.drafts["s1"] = "もう一度は送らない"
        let prompt = Task { await connection.send() }
        let create = Task { try await connection.create(folder: "/Users/me/git/pi-rs", text: "新しい") }
        let answer = Task { await connection.answer(approval, .allowOnce, seenAll: true, verifier: self.library.verifier) }
        let diff = Task { try await connection.diff() }
        await eventually("all sent") { ["session.prompt", "session.create", "approval.answer", "session.diff"].allSatisfy { self.count($0) == 1 } }
        let opened = count("session.open")
        mac.losing = []
        mac.restart()
        mac.drop(4001)
        await prompt.value
        await answer.value
        do {
            _ = try await create.value
            XCTFail("a lost answer is not a new session")
        } catch { XCTAssertEqual(error as? PiRemoteFailure, .uncertain) }
        let read = try await diff.value
        XCTAssertEqual(read.diff, "+a", "reading again is harmless")
        for method in ["session.prompt", "session.create", "approval.answer"] { XCTAssertEqual(count(method), 1, method) }
        XCTAssertEqual(count("session.diff"), 2)
        XCTAssertEqual(count("session.open"), opened + 1)
        XCTAssertNil(mac.requests.last { $0.method == "session.open" }?.params["after"])
        XCTAssertEqual(connection.notice, PiRemoteFailure.text(PiRemoteFailure.uncertain))
        XCTAssertEqual(connection.drafts["s1"], "もう一度は送らない")
    }

    func testAnOldVerificationIsNotSentLater() async throws {
        var now = ContinuousClock.now.advanced(by: .seconds(-299.7))
        library = PiRemoteLibrary(vault: vault, verifier: PiRemoteVerifier(now: { now }) {}, timing: timing,
                                  connect: mac.connect, api: { [mac] in mac.api() })
        let connection = try await open()
        mac.emit(["type": "approval", "approval": PiRemoteFakeMac.approval("p1")], in: "s1")
        await eventually("approval") { connection.transcript?.approvals.count == 1 }
        let approval = connection.transcript!.approvals[0]
        mac.losing = ["approval.answer"]
        let answer = Task { await connection.answer(approval, .allowOnce, seenAll: true, verifier: self.library.verifier) }
        await eventually("sent") { self.count("approval.answer") == 1 }
        now = .now
        library.enteredBackground()
        try await Task.sleep(for: .milliseconds(500))
        library.enteredForeground()
        await answer.value
        XCTAssertEqual(count("approval.answer"), 1)
        XCTAssertNotNil(connection.notice)
    }

    func testOfflineMacIsTriedAgainAndARemovedPhoneStops() async throws {
        let connection = try await open()
        mac.refusal = PiRemoteClosed(status: 409)
        mac.drop(4001)
        await eventually("offline") { connection.status == .offline }
        let tickets = mac.tickets
        await eventually("keeps trying") { self.mac.tickets > tickets + 2 }
        XCTAssertEqual(connection.status, .offline)
        connection.drafts["s1"] = "まだ送れない"
        await connection.send()
        XCTAssertEqual(connection.drafts["s1"], "まだ送れない")
        mac.refusal = nil
        await eventually("back") { connection.status == .online && connection.transcript != nil }

        mac.drop(4004)
        await eventually("stopped") { if case .stopped = connection.status { true } else { false } }
        let last = mac.tickets
        library.enteredBackground()
        library.enteredForeground()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(mac.tickets, last)
        connection.retry()
        await eventually("by hand") { connection.status == .online }
    }

    func testRetryRules() {
        typealias Retry = PiRemoteRetry
        XCTAssertEqual(Retry.after(PiRemoteClosed(code: 4003), wasOnline: true), .now)
        XCTAssertEqual(Retry.after(PiRemoteClosed(code: 4001), wasOnline: true), .offline)
        XCTAssertEqual(Retry.after(PiRemoteClosed(status: 409), wasOnline: false), .offline)
        func kind(_ error: Error, _ wasOnline: Bool = true) -> String {
            switch Retry.after(error, wasOnline: wasOnline) {
            case .now: "now"
            case .offline: "offline"
            case .later: "later"
            case .stop: "stop"
            }
        }
        XCTAssertEqual(kind(PiRemoteClosed(code: 4003), false), "later", "no loop without a pause")
        for error in [PiRemoteClosed(code: 4002), PiRemoteClosed(status: 401), PiRemoteClosed(status: 429), PiRemoteClosed()] {
            XCTAssertEqual(kind(error), "later")
        }
        XCTAssertEqual(kind(PiRemoteClosed(code: 4004)), "stop")
        for status in [401, 403, 404] {
            XCTAssertEqual(kind(TachyonAPI.APIError.http(status: status, code: nil, message: "")), "stop")
        }
        XCTAssertEqual(kind(TachyonAPI.APIError.http(status: 500, code: nil, message: "")), "later")
        XCTAssertEqual(kind(AuthService.AuthError.notLoggedIn), "stop")
        XCTAssertEqual(kind(PiRemoteFailure.version), "stop")
        XCTAssertEqual(kind(CryptoKitError.authenticationFailure), "later")
    }

    func testSilenceEndsTheConnection() async throws {
        var timing = timing
        timing.ping = .milliseconds(40)
        timing.silence = .milliseconds(200)
        makeLibrary(timing)
        let connection = try await open()
        let tickets = mac.tickets
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(mac.tickets, tickets, "pongs keep it open")
        XCTAssertEqual(connection.status, .online)
        mac.silent = true
        await eventually("made again") { self.mac.tickets > tickets }
        mac.silent = false
        await eventually("back") { connection.status == .online }
    }

    func testARequestWithoutAnAnswerEnds() async throws {
        var timing = timing
        timing.answer = .milliseconds(100)
        makeLibrary(timing)
        let connection = try await open()
        mac.losing = ["session.prompt", "models.list"]
        connection.drafts["s1"] = "返事なし"
        await connection.send()
        XCTAssertEqual(connection.notice, PiRemoteFailure.text(PiRemoteFailure.uncertain))
        do {
            _ = try await connection.models()
            XCTFail("no answer")
        } catch { XCTAssertEqual(error as? PiRemoteFailure, .silent) }
        XCTAssertEqual(count("session.prompt"), 1)
    }

    func testOnlyTheOpenedSessionChangesTheScreen() async throws {
        let connection = try await open()
        library.path = [.mac(mac.hostID)]
        library.follow()
        XCTAssertNil(connection.transcript)
        await eventually("closed") { self.count("session.close") == 1 }
        library.path = [.mac(mac.hostID), .session("s2")]
        library.follow()
        await eventually("second") { connection.transcript?.session.id == "s2" }
        mac.send(["event": ["type": "item", "item": ["id": "x", "kind": "user", "text": "別"]],
                  "session": "s1", "epoch": "e1", "seq": 1])
        mac.sessions.insert(PiRemoteFakeMac.session("s3", "増えた"), at: 0)
        mac.send(["event": ["type": "sessions"]])
        await eventually("list") { connection.sessions?.first?.id == "s3" }
        XCTAssertEqual(text(connection), [])
        library.presented = false
        library.follow()
        XCTAssertNil(library.connection)
    }

    func testWorkOfABotNamesItsPullRequestOnceItIsMade() async throws {
        let connection = try await open()
        XCTAssertNil(connection.transcript?.session.bot)
        func list(_ url: Any) {
            mac.sessions[0]["bot"] = ["pull_request": url]
            mac.send(["event": ["type": "sessions"]])
        }
        list(NSNull())
        await eventually("bot") { connection.sessions?.first?.bot != nil }
        XCTAssertNil(connection.sessions?.first?.bot?.link)
        list("https://github.com/acme/app/pull/7")
        await eventually("link") { connection.sessions?.first?.bot?.link?.path() == "/acme/app/pull/7" }
        list("https://example.com/acme/app/pull/7")
        await eventually("foreign") { connection.sessions?.first?.bot?.pullRequest?.contains("example.com") == true }
        XCTAssertNil(connection.sessions?.first?.bot?.link)
    }

    func testARetryAfterLeavingIsStillTheSameMessage() async throws {
        mac.sessions = [PiRemoteFakeMac.session("s1", "最初").merging(["bot": ["job": "J1", "pull_request": NSNull()]]) { $1 }]
        let first = try await open()
        first.drafts["s1"] = "色も直して"
        mac.workFailure = URLError(.networkConnectionLost)
        await first.send()
        library.presented = false
        library.follow()
        XCTAssertTrue(library.connections.isEmpty)

        let second = try await open()
        XCTAssertFalse(first === second)
        mac.workFailure = nil
        await second.send()
        XCTAssertEqual(mac.worked.count, 2)
        XCTAssertEqual(Set(mac.worked.map(\.id)).count, 1)
    }

    func testLeavingWhileAMessageToTheWorkIsSentKeepsIt() async throws {
        mac.sessions = [PiRemoteFakeMac.session("s1", "最初").merging(["bot": ["job": "J1", "pull_request": NSNull()]]) { $1 }]
        for failure in [URLError(.networkConnectionLost), nil] {
            let sent = mac.worked.count
            let first = try await open()
            first.drafts["s1"] = "色も直して"
            mac.workFailure = failure
            mac.whileWorking = { [library] in
                library?.presented = false
                library?.follow()
            }
            await first.send()
            XCTAssertTrue(library.connections.isEmpty)

            mac.workFailure = nil
            mac.whileWorking = nil
            let second = try await open()
            XCTAssertEqual(second.drafts["s1"], "色も直して")
            await second.send()
            XCTAssertNil(second.drafts["s1"])
            XCTAssertEqual(mac.worked.count, sent + 2)
            XCTAssertEqual(Set(mac.worked[sent...].map(\.id)).count, 1)
            library.presented = false
            library.follow()
        }
    }

    func testWorkOfABotGoesOnThroughTheServer() async throws {
        mac.sessions = [PiRemoteFakeMac.session("s1", "最初").merging(["bot": ["job": "J1", "pull_request": NSNull()]]) { $1 }]
        mac.items["s1"] = [["id": "i1", "kind": "user", "text": "直して"]]
        let connection = try await open()
        XCTAssertEqual(connection.workJob, "J1")
        connection.drafts["s1"] = " 色も直して "
        mac.workFailure = URLError(.networkConnectionLost)
        await connection.send()
        XCTAssertNotNil(connection.notice)
        XCTAssertEqual(connection.drafts["s1"], " 色も直して ")
        mac.workFailure = nil
        await connection.send()
        XCTAssertEqual(mac.worked.map(\.job), ["J1", "J1"])
        XCTAssertEqual(mac.worked.map(\.text), ["色も直して", "色も直して"])
        // The same text is the same message, so the server starts it once.
        XCTAssertEqual(Set(mac.worked.map(\.id)).count, 1)
        XCTAssertEqual(connection.accepted["s1"], "色も直して")
        connection.drafts["s1"] = "もう一つ"
        XCTAssertFalse(connection.canSend("s1"))

        mac.emit(["type": "state", "state": "running"], in: "s1")
        await eventually("started") { connection.accepted["s1"] == nil }
        XCTAssertFalse(connection.canSend("s1"))
        mac.emit(["type": "state", "state": "idle"], in: "s1")
        await eventually("ended") { connection.canSend("s1") }
        mac.workFailure = URLError(.networkConnectionLost)
        await connection.send()
        XCTAssertEqual(Set(mac.worked.map(\.id)).count, 2)
        // The work ran although its answer was lost. The retry waits for nothing.
        mac.emit(["type": "item", "item": ["id": "i2", "kind": "user", "text": "もう一つ"]], in: "s1")
        await eventually("ran") { connection.transcript?.items.last?.id == "i2" }
        mac.workFailure = nil
        await connection.send()
        XCTAssertEqual(Set(mac.worked.map(\.id)).count, 2)
        XCTAssertNil(connection.accepted["s1"])
        XCTAssertFalse(mac.requests.contains { $0.method == "session.prompt" })
    }

    func testLargeMessagesPassBothWays() async throws {
        let connection = try await open()
        let long = String(repeating: "長い文章 ", count: 40_000)
        mac.items["s1"] = [["id": "i1", "kind": "assistant", "text": long, "done": true]]
        connection.reopen()
        await eventually("large") { self.text(connection) == [long] }
        connection.drafts["s1"] = "x" + long + "x"
        await connection.send()
        XCTAssertEqual(mac.requests.last { $0.method == "session.prompt" }?.params["text"] as? String, "x" + long + "x")
        connection.drafts["s1"] = String(repeating: "a", count: PiRemoteFraming.maxMessage)
        await connection.send()
        XCTAssertEqual(connection.notice, PiRemoteFailure.text(PiRemoteFailure.tooLarge))
        XCTAssertEqual(connection.status, .online)
    }

    func testARefusedPairingAndTheWrongMacStoreNothing() async throws {
        makeLibrary()
        library.pair(try PiRemoteLink(mac.link), label: "iPhone")
        await eventually("digits") { self.mac.digits != nil }
        mac.decide(false)
        await eventually("refused") { if case .failed = self.library.pairing?.step { true } else { false } }
        XCTAssertTrue(vault.values.isEmpty)

        // The relay connects the phone to a Mac that knows the secret but has another key.
        let link = try PiRemoteLink(mac.link)
        mac.key = Curve25519.KeyAgreement.PrivateKey()
        let digits = mac.digits
        library.pair(link, label: "iPhone")
        await eventually("wrong Mac") {
            if case .failed(let text) = self.library.pairing?.step { text.contains("別の相手") } else { false }
        }
        XCTAssertEqual(mac.digits, digits, "nothing about this phone was sent")
        XCTAssertTrue(vault.values.isEmpty)
        XCTAssertTrue(mac.phones.isEmpty)
    }

    func testTheDigitsOfJoining() {
        // The example of pi-remote's PROTOCOL.md.
        let part = { (byte: UInt8) in Data(repeating: byte, count: 32) }
        XCTAssertEqual(PiRemoteJoin.digits(part(1), device: part(2), computer: part(3)), "895252")
        XCTAssertNotEqual(PiRemoteJoin.digits(part(1), device: part(3), computer: part(2)), "895252")
        XCTAssertEqual(PiRemoteJoin.bytes(PiRemoteJoin.hex(part(171))), part(171))
        XCTAssertNil(PiRemoteJoin.bytes(String(repeating: "A", count: 64)))
        XCTAssertNotEqual(PiRemoteJoin.number(), PiRemoteJoin.number())
    }

    func testANewDeviceIsLetInByAPairedOne() async throws {
        try await pair()
        await library.refresh()
        XCTAssertTrue(library.joinable.isEmpty, "this one is paired already")

        // Another device of the same account.
        vault.values = [:]
        library = nil
        makeLibrary()
        await library.refresh()
        let host = try XCTUnwrap(library.joinable.first)

        // An older pi-remote.
        library.join(host, label: "新しい iPhone")
        await eventually("outdated") {
            if case .failed(let text) = self.library.pairing?.step { text.contains("0.9.8") } else { false }
        }
        mac.letsJoin = true
        let before = mac.digits
        library.join(host, label: "新しい iPhone")
        await eventually("digits") { self.mac.digits != before }
        await eventually("same digits") { self.library.pairing?.step == .confirm(self.mac.digits!) }
        XCTAssertTrue(vault.values.isEmpty)
        mac.decide(true)
        await eventually("joined") { if case .done = self.library.pairing?.step { true } else { false } }
        XCTAssertEqual(mac.phones.count, 2)
        XCTAssertEqual(mac.phones.last?.key, library.macs.first?.publicKey)
        await eventually("no longer offered") { self.library.joinable.isEmpty }
    }

    func testAPairedDeviceAnswersForANewOne() async throws {
        let connection = try await open()
        let join = ["id": "j1", "label": "Pixel", "code": "012345"]
        mac.ask(join)
        await eventually("asked") { self.library.joinRequest?.code == "012345" }
        let request = try XCTUnwrap(library.joinRequest)
        XCTAssertEqual(request.spaced, "012 345")

        // Nobody confirmed that it is the owner: the question stays.
        verifies = false
        var problem = await connection.answer(request, allow: true, verifier: library.verifier)
        XCTAssertNil(problem)
        XCTAssertEqual(library.joinRequest, request)
        XCTAssertTrue(mac.joinAnswers.isEmpty)

        verifies = true
        problem = await connection.answer(request, allow: true, verifier: library.verifier)
        XCTAssertNil(problem)
        XCTAssertEqual(mac.joinAnswers, ["allow"])
        XCTAssertNil(library.joinRequest)

        // Refusing asks for nobody, and a request can end elsewhere.
        mac.ask(join)
        await eventually("asked again") { self.library.joinRequest != nil }
        asked = 0
        library.answer(request, allow: false)
        await eventually("refused") { self.mac.joinAnswers == ["allow", "deny"] }
        XCTAssertEqual(asked, 0)
        mac.ask(join)
        await eventually("a third time") { self.library.joinRequest != nil }
        mac.ask(nil)
        await eventually("over") { self.library.joinRequest == nil }
    }

    func testPairingAgainReplacesTheOldKeyAndRemovingUnpairs() async throws {
        try await pair()
        let first = library.macs[0].publicKey
        try await pair()
        XCTAssertEqual(library.macs.count, 1)
        XCTAssertNotEqual(library.macs[0].publicKey, first)
        XCTAssertEqual(mac.phones.map(\.key), [library.macs[0].publicKey])
        XCTAssertTrue(library.registered(library.macs[0]))
        try await library.remove(library.macs[0])
        XCTAssertTrue(mac.phones.isEmpty)
        XCTAssertTrue(vault.values.isEmpty)
        XCTAssertTrue(library.macs.isEmpty)
    }

    func testCreateReadsTheNewSession() async throws {
        let connection = try await open()
        let id = try await connection.create(folder: "/Users/me/git/pi-rs", text: "はじめ")
        XCTAssertEqual(mac.requests.last { $0.method == "session.create" }?.params["aiReview"] as? Bool, true)
        library.path = [.mac(mac.hostID), .session(id)]
        library.follow()
        await eventually("new") { self.text(connection) == ["はじめ"] }
        XCTAssertEqual(connection.transcript?.mode, .ai)
        XCTAssertEqual(count("session.mode"), 0, "the Mac chooses AI review before the first prompt")
    }

    func testANewSessionStartsWithTheChosenModelAndMode() async throws {
        let connection = try await open()
        let folder = "/Users/me/git/pi-rs"
        let model = try await connection.models(folder: folder).models[0]
        XCTAssertEqual(mac.requests.last { $0.method == "models.forFolder" }?.params["folder"] as? String, folder)
        do {
            _ = try await connection.create(folder: folder, text: "はじめ", mode: .auto)
            XCTFail("full auto needs the owner")
        } catch {}
        let id = try await connection.create(folder: folder, text: "はじめ", model: model, mode: .confirm)
        let sent = mac.requests.last { $0.method == "session.createWithModel" }?.params
        XCTAssertEqual(sent?["provider"] as? String, model.provider)
        XCTAssertEqual(sent?["id"] as? String, model.id)
        XCTAssertEqual(sent?["aiReview"] as? Bool, true)
        XCTAssertEqual(sent?["verified"] as? Bool, false)
        library.path = [.mac(mac.hostID), .new]
        library.follow()
        XCTAssertNil(connection.openID)
        library.path = [.mac(mac.hostID), .session(id)]
        library.follow()
        await eventually("new") { connection.transcript?.mode == .confirm }
        XCTAssertEqual(connection.transcript?.model?.same(as: model), true)
    }

    func testANewSessionStartsInANewWorktreeWhereTheMacOffersIt() async throws {
        let folder = "/Users/me/git/pi-rs"
        mac.folders = [["path": folder, "name": "pi-rs", "new_worktree": true], ["path": "/Users/me", "name": "me"]]
        let connection = try await open()
        do {
            _ = try await connection.create(folder: "/Users/me", text: "はじめ", worktree: true)
            XCTFail("it would start in the folder itself")
        } catch { XCTAssertEqual(error as? PiRemoteFailure, .version) }
        XCTAssertEqual(count("session.create"), 0)
        _ = try await connection.create(folder: folder, text: "はじめ")
        XCTAssertNil(mac.requests.last { $0.method == "session.create" }?.params["worktree"])
        let id = try await connection.create(folder: folder, text: "はじめ", worktree: true)
        XCTAssertEqual(mac.requests.last { $0.method == "session.create" }?.params["worktree"] as? Bool, true)
        await connection.refreshSessions()
        XCTAssertEqual(connection.sessions?.first { $0.id == id }?.worktree, true)
    }

    /// pi-remote 0.6.1 takes a model but no mode, and does not tell the default.
    func testAMacThatTakesOnlyAModel() async throws {
        mac.supportsModeChoice = false
        let connection = try await open()
        let folder = "/Users/me/git/pi-rs"
        let models = try await connection.models(folder: folder)
        XCTAssertNil(models.current)
        do {
            _ = try await connection.create(folder: folder, text: "はじめ", model: models.models[0], mode: .confirm)
            XCTFail("the first turn would run in another mode")
        } catch { XCTAssertEqual(error as? PiRemoteFailure, .version) }
        XCTAssertEqual(count("session.createWithModel"), 0)
        _ = try await connection.create(folder: folder, text: "はじめ", model: models.models[0])
        XCTAssertEqual(count("session.createWithModel"), 1)
        XCTAssertEqual(count("session.create"), 0)
        XCTAssertNil(mac.requests.last { $0.method == "session.createWithModel" }?.params["mode"])
    }

    func testArchivingAndDeletingMoveOnlyWhatTheMacAccepted() async throws {
        let connection = try await open()
        mac.sessions.append(PiRemoteFakeMac.session("junk", "Reply with OK"))
        mac.sessions.append(PiRemoteFakeMac.session("busy", "作業中", state: "running"))
        await connection.refreshSessions()
        // The list of the new connection can still be on its way. Then it is asked for again after that.
        await eventually("listed") { connection.sessions?.count == 4 }
        let before = connection.sessions?.map(\.id).sorted()
        XCTAssertNil(connection.archived)
        try await connection.setArchived(true, "junk")
        XCTAssertEqual(connection.sessions?.contains { $0.id == "junk" }, false)
        try await connection.refreshArchive()
        XCTAssertEqual(connection.archived?.map(\.id), ["junk"])
        try await connection.setArchived(false, "junk")
        XCTAssertEqual(connection.archived, [])
        await connection.refreshSessions()
        XCTAssertEqual(connection.sessions?.map(\.id).sorted(), before)

        for body in [{ try await connection.setArchived(true, "busy") }, { try await connection.delete("busy") }]
            as [@MainActor () async throws -> Void] {
            do { try await body(); XCTFail("a running session") } catch PiRemoteFailure.refused(let code, _) {
                XCTAssertEqual(code, "busy")
            }
        }
        XCTAssertEqual(connection.sessions?.contains { $0.id == "busy" }, true)
        try await connection.delete("junk")
        XCTAssertEqual(connection.sessions?.contains { $0.id == "junk" }, false)
        XCTAssertFalse(mac.sessions.contains { $0["id"] as? String == "junk" })
    }

    func testAnOlderMacIsNotAskedToArchive() async throws {
        mac.supportsArchive = false
        let connection = try await open()
        for body in [{ try await connection.setArchived(true, "s1") }, { try await connection.delete("s1") },
                     { try await connection.refreshArchive() }] as [@MainActor () async throws -> Void] {
            do { try await body(); XCTFail("an older Mac") } catch { XCTAssertEqual(error as? PiRemoteFailure, .version) }
        }
        XCTAssertEqual(count("session.archive") + count("session.delete"), 0)
    }

    func testAnOlderMacIsNeverSentAChoiceItWouldIgnore() async throws {
        mac.supportsModelChoice = false
        mac.supportsModeChoice = false
        let connection = try await open()
        let folder = "/Users/me/git/pi-rs"
        do {
            _ = try await connection.models(folder: folder)
            XCTFail("an older Mac needs a session")
        } catch { XCTAssertEqual(error as? PiRemoteFailure, .version) }
        do {
            _ = try await connection.create(folder: folder, text: "はじめ", mode: .confirm)
            XCTFail("the first turn would run in another mode")
        } catch { XCTAssertEqual(error as? PiRemoteFailure, .version) }
        XCTAssertEqual(count("session.create"), 0)
        _ = try await connection.create(folder: folder, text: "はじめ")
        XCTAssertNil(mac.requests.last { $0.method == "session.create" }?.params["mode"])
    }

    func testAddingAFolderOffersItForANewSession() async throws {
        let connection = try await open()
        XCTAssertEqual(connection.folders.map(\.name), ["pi-rs"])
        let folder = "/Users/me/git/tachyon-ai"
        let folders = try await connection.addFolder(folder)
        XCTAssertEqual(folders.first?.path, folder)
        XCTAssertEqual(connection.folders.first?.path, folder)
        XCTAssertEqual(mac.requests.last { $0.method == "folders.add" }?.params["folder"] as? String, folder)
        // The same folder twice stays once.
        let again = try await connection.addFolder(folder)
        XCTAssertEqual(again.filter { $0.path == folder }.count, 1)
    }

    func testAnOlderMacIsNotAskedToAddAFolder() async throws {
        mac.supportsFolderAdd = false
        let connection = try await open()
        do {
            _ = try await connection.addFolder("/Users/me/git/tachyon-ai")
            XCTFail("an older Mac")
        } catch {
            XCTAssertEqual(error as? PiRemoteFailure, .version)
        }
        XCTAssertEqual(count("folders.add"), 0)
    }

    private func photo(width: Int = 40, height: Int = 30) throws -> PiRemoteImage {
        try PiRemoteImage.make(png(width: width, height: height))
    }

    private func png(width: Int, height: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    func testPhotosAreMadeSmallOnThisDevice() throws {
        let small = try photo()
        XCTAssertEqual(small.mimeType, "image/png", "a small image goes as it is")
        let large = try photo(width: 3200, height: 2000)
        XCTAssertEqual(large.mimeType, "image/jpeg")
        let source = try XCTUnwrap(CGImageSourceCreateWithData(large.data as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, PiRemoteImage.maximumPixels)
        XCTAssertEqual(properties[kCGImagePropertyPixelHeight] as? Int, 980)
        XCTAssertThrowsError(try PiRemoteImage.make(Data("not an image".utf8))) {
            XCTAssertEqual($0 as? PiRemoteImage.Problem, .unreadable)
        }
        XCTAssertNoThrow(try PiRemoteImage.check(Array(repeating: small, count: 4)))
        XCTAssertThrowsError(try PiRemoteImage.check(Array(repeating: small, count: 5))) {
            XCTAssertEqual($0 as? PiRemoteImage.Problem, .tooMany)
        }
        let huge = PiRemoteImage(data: Data(count: 4_600_000), mimeType: "image/jpeg")
        XCTAssertThrowsError(try PiRemoteImage.check([huge])) { XCTAssertEqual($0 as? PiRemoteImage.Problem, .tooLarge) }
    }

    func testPhotosGoWithAMessageAlsoWithoutText() async throws {
        let connection = try await open()
        XCTAssertTrue(connection.supportsImages)
        XCTAssertEqual(WorkPhotos(connection: connection), .available)
        let image = try photo()
        connection.images["s1"] = [image]
        XCTAssertTrue(connection.canSend("s1"), "photos may go without text")
        await connection.send()
        let prompt = try XCTUnwrap(mac.requests.last { $0.method == "session.prompt" })
        XCTAssertEqual(prompt.params["text"] as? String, "")
        let sent = try XCTUnwrap(prompt.params["images"] as? [[String: Any]])
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?["mimeType"] as? String, "image/png")
        XCTAssertEqual((sent.first?["data"] as? String).flatMap { Data(base64Encoded: $0) }, image.data)
        XCTAssertNil(connection.images["s1"])
        XCTAssertNil(connection.notice)

        connection.drafts["s1"] = "この画面のとおりに直して"
        connection.images["s1"] = [image, image]
        await connection.send()
        let next = try XCTUnwrap(mac.requests.last { $0.method == "session.prompt" })
        XCTAssertEqual(next.params["text"] as? String, "この画面のとおりに直して")
        XCTAssertEqual((next.params["images"] as? [[String: Any]])?.count, 2)

        connection.drafts["s1"] = "文字だけ"
        await connection.send()
        XCTAssertNil(mac.requests.last { $0.method == "session.prompt" }?.params["images"], "nothing for a message without photos")
    }

    func testANewSessionStartsWithPhotosAndShowsThem() async throws {
        let connection = try await open()
        let image = try photo()
        let id = try await connection.create(folder: "/Users/me/git/pi-rs", text: "", images: [image])
        let sent = mac.requests.last { $0.method == "session.create" }?.params
        XCTAssertEqual((sent?["images"] as? [[String: Any]])?.count, 1)
        library.path = [.mac(mac.hostID), .session(id)]
        library.follow()
        await eventually("new") { connection.transcript?.session.id == id }
        XCTAssertEqual(connection.transcript?.items.first?.images, [image.data])
    }

    func testTranscriptShowsHowManyPhotosWereSent() throws {
        let item = try JSONDecoder().decode(PiRemoteItem.self,
                                            from: Data(#"{"id":"u","kind":"user","text":"","images":2}"#.utf8))
        XCTAssertEqual(item.content, .user(""))
        XCTAssertEqual(item.imageCount, 2)
        XCTAssertTrue(item.images.isEmpty)
    }

    func testAnAgentWithoutPhotosKeepsTheDraft() async throws {
        let connection = try await open()
        mac.textOnly = ["s1", "new"]
        let image = try photo()
        connection.drafts["s1"] = "見て"
        connection.images["s1"] = [image]
        await connection.send()
        XCTAssertEqual(count("session.prompt"), 1)
        XCTAssertEqual(connection.drafts["s1"], "見て")
        XCTAssertEqual(connection.images["s1"], [image])
        XCTAssertEqual(connection.notice, PiRemoteFailure.text(PiRemoteFailure.refused(code: "unsupported", message: "")))
        XCTAssertTrue(connection.notice?.contains("写真を受け取れません") == true)
        do {
            _ = try await connection.create(folder: "/Users/me/git/pi-rs", text: "見て", images: [image])
            XCTFail("the agent takes no photos")
        } catch { XCTAssertEqual(error as? PiRemoteFailure, .refused(code: "unsupported", message: "this agent takes no images")) }
    }

    func testAnOlderMacIsNotSentPhotos() async throws {
        XCTAssertEqual(WorkPhotos(connection: nil), .none)
        mac.supportsImages = false
        let connection = try await open()
        XCTAssertFalse(connection.supportsImages)
        XCTAssertEqual(WorkPhotos(connection: connection), .needsUpdate)
        connection.drafts["s1"] = "見て"
        connection.images["s1"] = [try photo()]
        XCTAssertFalse(connection.canSend("s1"))
        await connection.send()
        XCTAssertEqual(count("session.prompt"), 0)
        do {
            _ = try await connection.create(folder: "/Users/me/git/pi-rs", text: "見て", images: [try photo()])
            XCTFail("an older Mac would drop the photos")
        } catch { XCTAssertEqual(error as? PiRemoteFailure, .version) }
        XCTAssertEqual(count("session.create"), 0)
    }
}

/// The real socket against a small server on this machine: the ticket's place,
/// the refusal status and the close codes come from the system's WebSocket.
final class PiRemoteWebSocketTests: XCTestCase {
    /// Answers one connection with `reply`, which gets the request's text.
    private func serve(_ reply: @escaping @Sendable (String) -> Data) async throws -> (NWListener, URL) {
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                connection.send(content: reply(String(decoding: data ?? Data(), as: UTF8.self)), completion: .idempotent)
            }
        }
        let port: NWEndpoint.Port = try await withCheckedThrowingContinuation { done in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    done.resume(returning: listener.port!)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    done.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: .global())
        }
        return (listener, URL(string: "ws://127.0.0.1:\(port)/connect")!)
    }

    private static func accept(_ request: String, _ frames: [UInt8]) -> Data {
        let key = request.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("sec-websocket-key:") }?
            .split(separator: ":")[1].trimmingCharacters(in: .whitespaces) ?? ""
        let hash = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8)))
        return Data(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            + "Sec-WebSocket-Accept: \(hash.base64EncodedString())\r\n\r\n").utf8) + frames
    }

    func testCloseCodesTextAndTheTicketHeader() async throws {
        for code in [4001, 4003, 4004] {
            let (listener, url) = try await serve { request in
                let line = request.components(separatedBy: "\r\n")[0]
                let ticket = request.lowercased().contains("x-realtime-ticket: secret-ticket")
                guard ticket, !line.contains("secret") else { return Data("HTTP/1.1 400 Bad\r\n\r\n".utf8) }
                return Self.accept(request, [0x81, 2, 0x68, 0x69, 0x82, 1, 7, 0x88, 2, UInt8(code >> 8), UInt8(code & 255)])
            }
            defer { listener.cancel() }
            let socket = PiRemoteWebSocket(ticket: "secret-ticket", endpoint: url)
            let first = try await socket.receive()
            XCTAssertEqual(first, .text("hi"))
            let second = try await socket.receive()
            XCTAssertEqual(second, .data(Data([7])))
            do {
                _ = try await socket.receive()
                XCTFail("closed")
            } catch { XCTAssertEqual(error as? PiRemoteClosed, PiRemoteClosed(code: code)) }
        }
    }

    func testRefusalsAndRedirects() async throws {
        for (answer, status) in [("409 Conflict", 409), ("401 Unauthorized", 401), ("429 Too Many", 429),
                                 ("302 Found\r\nLocation: http://127.0.0.1:9/", 302)] {
            let (listener, url) = try await serve { _ in Data("HTTP/1.1 \(answer)\r\nContent-Length: 0\r\n\r\n".utf8) }
            defer { listener.cancel() }
            let socket = PiRemoteWebSocket(ticket: "t", endpoint: url)
            do {
                _ = try await socket.receive()
                XCTFail("refused")
            } catch { XCTAssertEqual((error as? PiRemoteClosed)?.status, status) }
        }
    }

    func testClosingEndsAWaitingReceive() async throws {
        let (listener, url) = try await serve { Self.accept($0, [0x81, 2, 0x68, 0x69]) }
        defer { listener.cancel() }
        let socket = PiRemoteWebSocket(ticket: "t", endpoint: url)
        _ = try await socket.receive()
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            socket.close()
        }
        do {
            _ = try await socket.receive()
            XCTFail("closed")
        } catch { XCTAssertTrue(error is PiRemoteClosed) }
    }

    func testFoldersReadWell() {
        let home = PiRemoteFolder(path: "/Users/me", name: "me")
        let copy = PiRemoteFolder(path: "/Users/me/git/pi-rs/.claude/worktrees/resume-95", name: "resume-95")
        XCTAssertEqual(home.shortPath, "~")
        XCTAssertEqual(PiRemoteFolder(path: "/Users/me/git/pi-rs", name: "pi-rs").shortPath, "~/git/pi-rs")
        XCTAssertEqual(PiRemoteFolder(path: "/opt/work", name: "work").shortPath, "/opt/work")
        XCTAssertNil(home.copyOf)
        XCTAssertEqual(copy.copyOf, "pi-rs")
        XCTAssertTrue(copy.matches("PI-RS resume"))
        XCTAssertTrue(copy.matches(" "))
        XCTAssertFalse(copy.matches("library"))
    }
}
