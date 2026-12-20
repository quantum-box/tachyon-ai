import XCTest
@testable import TachyonAI

private let replacement = "```python\ndef greet(name):\n    return 'Hello ' + name\n```\n"

private func sampleFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "BotTest-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}

private func write(_ body: String, _ url: URL) throws {
    try Data(body.utf8).write(to: url)
}

@MainActor
private final class LocalSlot {
    var state = BotMacTarget.Phase.queued
    var events: [String] = []
    var dropReceipt = false
    var registrationKey = "local-only"
    var instruction = "Greet the user"
    var target: BotMacTarget {
        BotMacTarget(id: "mac", label: "Work", lastSeenAt: nil, requestId: "job", fileName: "greet.py",
                     instruction: instruction, state: state, submittedAt: nil, updatedAt: "now")
    }

    func act(_ bot: String, _ action: BotMacAction) async throws -> BotMacTarget? {
        XCTAssertEqual(bot, "bot")
        if case .register(let label, let key) = action {
            XCTAssertEqual(label, "Work")
            XCTAssertEqual(key.count, 64)
            XCTAssertEqual(Set(action.fields.keys), ["action", "label", "device_key"])
            registrationKey = key
            return BotMacTarget(id: "mac", label: label, lastSeenAt: nil, requestId: nil,
                                fileName: nil, instruction: nil, state: .idle, submittedAt: nil, updatedAt: "now")
        }
        XCTAssertEqual(action.fields["device_key"] as? String, registrationKey)
        switch action {
        case .poll: return target
        case .advance(_, _, let request, let step):
            XCTAssertEqual(request, "job")
            events.append(step.rawValue)
            switch (state, step) {
            case (.queued, .begin): state = .preparing
            case (.preparing, .ready): state = .review
            case (.review, .apply): state = .applying
            case (.applying, .done):
                if dropReceipt { dropReceipt = false; throw URLError(.timedOut) }
                state = .applied
            case (.review, .discard): state = .discarded
            case (_, .fail): state = .failed
            default: throw BotWorkError.lost
            }
            return target
        default: XCTFail("unexpected registration"); return nil
        }
    }
}

final class BotMacTests: XCTestCase {
    func testOnlyBoundedRelativeSourcePaths() {
        XCTAssertTrue(BotMacBrief.validLabel("Mac のデモ"))
        for name in ["", "/Users/work", "a:b", " a", "a\\b", "a\u{200b}", String(repeating: "あ", count: 49)] {
            XCTAssertFalse(BotMacBrief.validLabel(name))
        }
        XCTAssertTrue(BotMacBrief(file: "a.js", instruction: "最初の行\n次の行").valid)
        XCTAssertFalse(BotMacBrief(file: "a.js", instruction: "a\u{202e}b").valid)
        for name in ["src/挨拶.ts", "Greeting.py", "My Files/greet.swift"] {
            XCTAssertTrue(BotMacBrief.validFile(name), name)
        }
        for name in ["", "a/../bad.py", "/path/hi.py", "hello", ".env", "a//b.rs",
                     ".ssh/secret.rs", "src/.env.js", "a.js/dir", "build.sh", "bad\u{202e}.md",
                     "tool/./x.py", "node_modules/a.js", "foo\\\\bar.swift", "-h.txt"] {
            XCTAssertFalse(BotMacBrief.validFile(name), name)
        }
        XCTAssertFalse(BotMacBrief(file: "a.js", instruction: String(repeating: "あ", count: 1366)).valid)
        XCTAssertFalse(BotMacBrief(file: "a.js", instruction: " \n").valid)
        XCTAssertThrowsError(try BotWorkFolder(FileManager.default.homeDirectoryForCurrentUser))
    }

    func testDiffPreservesBlankLinesAndMissingNewlineAndBoundsTheFallback() {
        let diff = BotLineDiff(before: "same\n\nold", after: "same\n\nnew\n")
        XCTAssertEqual(diff.rows.map(\.old), [1, 2, 3, nil])
        XCTAssertEqual(diff.rows.map(\.new), [1, 2, nil, 3])
        XCTAssertEqual(diff.rows.map(\.text), ["same", "", "old ⟨改行なし⟩", "new"])
        XCTAssertEqual(BotLineDiff(before: "", after: "first\n").additions, 1)
        XCTAssertEqual(BotLineDiff(before: "é\n", after: "e\u{301}\n").removals, 1)
        let many = String(repeating: "a\n", count: 1_100)
        let large = BotLineDiff(before: many, after: many + "b\n")
        XCTAssertEqual(large.removals, 1_100)
        XCTAssertEqual(large.additions, 1_101)
    }

    func testScopeIsBoundToSubjectTenantAndOrigin() {
        func token(_ sub: String) -> String {
            let body = Data(#"{"iss":"example","sub":"\#(sub)"}"#.utf8).base64EncodedString()
            return "test." + body.replacingOccurrences(of: "=", with: "") + ".sample"
        }
        let api = URL(string: "https://api.n1.tachy.one")!
        let scope = BotMacScope(endpoint: api, tenant: "one", accessToken: token("first"))
        XCTAssertNotNil(scope)
        XCTAssertNotEqual(scope, BotMacScope(endpoint: api, tenant: "two", accessToken: token("first")))
        XCTAssertNotEqual(scope, BotMacScope(endpoint: api, tenant: "one", accessToken: token("second")))
        XCTAssertNil(BotMacScope(endpoint: api, tenant: nil, accessToken: token("first")))
        XCTAssertNil(BotMacScope(endpoint: URL(string: "https://bot.invalid")!, tenant: "one", accessToken: token("first")))
        XCTAssertNil(BotMacScope(endpoint: api, tenant: "one", accessToken: "missing"))
    }

    func testCandidateDoesNotWriteUntilApprovalAndUsesExclusiveCreate() throws {
        let dir = try sampleFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let folder = try BotWorkFolder(dir)
        let path = dir.appending(path: "hello.py")
        let before = try folder.snapshot("hello.py")
        XCTAssertFalse(before.existed)
        let proposal = try BotProposal(request: "job", before: before, completion: replacement)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
        try folder.apply(proposal)
        XCTAssertEqual(try Data(contentsOf: path), proposal.content)
        XCTAssertThrowsError(try folder.apply(proposal))
        let saved = try folder.snapshot("hello.py")
        let edit = try BotProposal(request: "edit", before: saved, completion: replacement.replacingOccurrences(of: "Hello", with: "Hi"))
        try folder.apply(edit)
        XCTAssertEqual(try Data(contentsOf: path), edit.content)
        try write("A concurrent change", path)
        XCTAssertThrowsError(try folder.apply(edit))
        XCTAssertEqual(try String(contentsOf: path, encoding: .utf8), "A concurrent change")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["hello.py"])
    }

    func testDoesNotFollowLinksOrAReplacedRoot() throws {
        let tmp = try sampleFolder()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let files = FileManager.default
        let root = tmp.appending(path: "repo")
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        let outside = tmp.appending(path: "sibling.py")
        try write("not for the agent", outside)
        let folder = try BotWorkFolder(root)
        try files.createSymbolicLink(at: root.appending(path: "link"), withDestinationURL: tmp)
        try files.createSymbolicLink(at: root.appending(path: "alias.py"), withDestinationURL: outside)
        try files.linkItem(at: outside, to: root.appending(path: "hard.py"))
        for path in ["../sibling.py", "missing/a.rs", "link/sibling.py", "link/new.py", "alias.py", "hard.py"] {
            XCTAssertThrowsError(try folder.snapshot(path), path)
        }
        let proposal = try BotProposal(request: "job", before: folder.snapshot("draft.py"), completion: replacement)
        try files.createSymbolicLink(at: root.appending(path: "draft.py"), withDestinationURL: outside)
        XCTAssertThrowsError(try folder.apply(proposal))
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "not for the agent")
        try files.moveItem(at: root, to: tmp.appending(path: "old"))
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        XCTAssertThrowsError(try folder.snapshot("draft.py"))
        XCTAssertThrowsError(try folder.apply(proposal))
    }

    func testNoPartialOrBinaryCandidateAndNoParametersFromTheUser() throws {
        let tmp = try sampleFolder()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let folder = try BotWorkFolder(tmp)
        let source = tmp.appending(path: "file.swift")
        for bad in ["\u{0}", String(repeating: "a", count: 12289)] {
            try write(bad, source)
            XCTAssertThrowsError(try folder.snapshot("file.swift"))
        }
        try write("original", source)
        let before = try folder.snapshot("file.swift")
        for result in ["", "```swift\nlet x", "```\n\n```", replacement + replacement, "These are notes.", "```\n\u{0}\n```"] {
            XCTAssertThrowsError(try BotProposal(request: "a", before: before, completion: result))
        }
        let brief = BotMacBrief(file: "file.swift", instruction: "--extension @ignored --allow-commands")
        let body = try BotMacPi.prompt(brief, before: before)
        let args = BotMacPi.arguments
        XCTAssertTrue(String(decoding: body, as: UTF8.self).contains("@ignored"))
        for flag in ["--no-tools", "--no-trust", "--no-mcp", "--no-skills", "--no-extensions", "--no-session", "--offline"] {
            XCTAssertTrue(args.contains(flag))
        }
        XCTAssertFalse(args.contains("@ignored") || args.contains("--allow-commands"))
        XCTAssertFalse(args.contains("file.swift") || args.contains(tmp.path))
    }

    @MainActor
    private func staged(_ tmp: URL, slot: LocalSlot) async throws -> (BotMacHost, BotMacStorage) {
        let storage = BotMacStorage(url: tmp.appending(path: "state/registrations.json"))
        let folder = try BotWorkFolder(tmp)
        try storage.save([.init(id: "mac", bot: "bot", folder: folder, key: "local-only")])
        let host = try BotMacHost(storage: storage, send: slot.act, propose: { _, before, id in
            try BotProposal(request: id, before: before, completion: replacement)
        })
        await host.poll()
        for _ in 0..<100 where slot.state != .review { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(slot.state, .review)
        XCTAssertEqual(slot.events, ["begin", "ready"])
        XCTAssertNil(host.proposal(slot.target, bot: "other"))
        XCTAssertNotNil(host.proposal(slot.target, bot: "bot"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp.appending(path: "greet.py").path))
        let attrs = try FileManager.default.attributesOfItem(atPath: storage.url.path)
        XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o600)
        return (host, storage)
    }

    @MainActor
    func testResumeAndLostAcknowledgementNeverRepeatTheWrite() async throws {
        let tmp = try sampleFolder()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let slot = LocalSlot()
        let (host, storage) = try await staged(tmp, slot: slot)
        host.stop()
        let restarted = try BotMacHost(storage: storage, send: slot.act)
        let original = tmp.appending(path: "greet.py")
        slot.dropReceipt = true
        do {
            try await restarted.decide(bot: "bot", target: slot.target, apply: true)
            XCTFail("lost response was not reported")
        } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
        try write("subsequent edit", original)
        await restarted.poll()
        await restarted.poll()
        XCTAssertEqual(slot.events, ["begin", "ready", "apply", "done", "done"])
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "subsequent edit")
        XCTAssertNil(try storage.load().first?.proposal)
    }

    @MainActor
    func testCancelledRequestRejectedEvenWithOldReviewStillOnScreen() async throws {
        let tmp = try sampleFolder()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let slot = LocalSlot()
        let (host, storage) = try await staged(tmp, slot: slot)
        let stale = slot.target
        slot.state = .cancelled
        do {
            try await host.decide(bot: "bot", target: stale, apply: true)
            XCTFail("cancelled job saved")
        } catch {}
        await host.poll()
        XCTAssertNil(try storage.load().first?.proposal)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp.appending(path: "greet.py").path))
    }

    @MainActor
    func testKeepKeysOnTemporaryFailureButRetireAfterConfirmedUnregister() async throws {
        let tmp = try sampleFolder()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let slot = LocalSlot()
        let (host, storage) = try await staged(tmp, slot: slot)
        host.stop()
        var onServer: Bool?
        let resumed = try BotMacHost(storage: storage, send: { _, _ in
            throw TachyonAPI.APIError.http(status: 404, code: nil, message: "")
        }, registered: { bot, id in
            XCTAssertEqual(bot, "bot")
            XCTAssertEqual(id, "mac")
            return onServer
        })
        await resumed.poll()
        XCTAssertNotNil(resumed.issues["mac"])
        XCTAssertNotNil(try storage.load().first?.proposal)
        onServer = false
        await resumed.poll()
        XCTAssertTrue(try storage.load().isEmpty)
        XCTAssertNil(resumed.location("mac", bot: "bot"))
        XCTAssertNil(resumed.issues["mac"])
    }

    @MainActor
    func testDiscardAndChangeOfAccount() async throws {
        let tmp = try sampleFolder()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let slot = LocalSlot()
        let (host, storage) = try await staged(tmp, slot: slot)
        let target = slot.target
        try await host.decide(bot: "bot", target: target, apply: false)
        XCTAssertEqual(slot.state, .discarded)
        XCTAssertNil(try storage.load().first?.proposal)
        host.stop()
        XCTAssertNil(host.location(target.id, bot: "bot"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp.appending(path: "greet.py").path))
    }

    @MainActor
    func testLocalPiWithSyntheticInput() async throws {
        guard ProcessInfo.processInfo.environment["TACHYON_BOT_PI_SMOKE"] == "1" else {
            throw XCTSkip("Opt in with a local installation of pi-rs and qwen2.5:7b")
        }
        let tmp = try sampleFolder()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let folder = try BotWorkFolder(tmp)
        let file = tmp.appending(path: "greet.py")
        let slot = LocalSlot()
        slot.instruction = "Define the Python function greet(name) returning Hello followed by a space, the name and a period."
        let storage = BotMacStorage(url: tmp.appending(path: "state/registrations.json"))
        let host = try BotMacHost(storage: storage, send: slot.act)
        defer { host.stop() }
        let target = try await host.register(bot: "bot", label: "Work", folder: folder)
        XCTAssertEqual(target.state, .idle)
        XCTAssertEqual(host.location(target.id, bot: "bot"), folder.path)
        let deadline = ContinuousClock.now + .seconds(225)
        while [.queued, .preparing].contains(slot.state), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(slot.events, ["begin", "ready"])
        let proposal = try XCTUnwrap(host.proposal(slot.target, bot: "bot"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(proposal.after.contains("def greet("))
        try await host.decide(bot: "bot", target: slot.target, apply: true)
        XCTAssertEqual(slot.events, ["begin", "ready", "apply", "done"])
        XCTAssertNil(try storage.load().first?.proposal)
        XCTAssertEqual(try Data(contentsOf: file), proposal.content)
        try host.forget(target.id)
        XCTAssertTrue(try storage.load().isEmpty)
    }
}
