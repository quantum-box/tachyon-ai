package com.quantumbox.tachyonai

import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import org.json.JSONArray
import org.json.JSONObject

internal fun demoMacs(): Macs? = DemoMac()

private fun obj(vararg pairs: Pair<String, Any>) = JSONObject().apply {
    pairs.forEach { (name, value) -> put(name, value) }
}

private const val PROJECT = "/Users/demo/git/tachyon-ai"
private const val WORKTREE = "/Users/demo/git/worktrees/login-fix"
private const val PI = "/Users/demo/git/pi-rs"
private const val PATCH = "--- a/README.md\n+++ b/README.md\n@@ -1 +1,2 @@\n # Tachyon AI\n+Run ./gradlew installDebug to install the app."

private class DemoSession(val id: String, val folder: String, val title: String, val bot: JSONObject? = null,
    val agent: String? = null) {
    var seq = 0L
    var state = "idle"
    var mode = "ai"

    fun withMode(row: JSONObject) = row.put("mode", if (mode == "ai") "confirm" else mode)
        .put("aiReview", mode == "ai")

    var model = "gpt-6"
    var change = ""
    var approval: JSONObject? = null
    var job: Job? = null
    var archived = false
    val items = mutableListOf<JSONObject>()
    fun add(kind: String, text: String): JSONObject {
        val row = obj("id" to items.size.toString(), "kind" to kind, "text" to text)
        items.add(row)
        return row
    }

    fun tool(name: String, title: String, output: String, status: String = "done", diff: String = "") {
        add("tool", "").put("name", name).put("title", title).put("output", output).put("status", status).put("diff", diff)
    }

    fun summary() = obj(
        "id" to id, "title" to title, "state" to state, "folder" to folder,
        "folder_name" to folder.substringAfterLast('/'), "updated_at" to System.currentTimeMillis(),
        "in_terminal" to false,
    ).apply {
        bot?.let { put("bot", it) }
        agent?.let { put("agent", it) }
        if (folder == PROJECT || folder == WORKTREE) put("repository", "quantum-box/tachyon-ai")
        if (folder == WORKTREE) put("worktree", true).put("folder_name", "tachyon-ai")
    }
}

private class DemoMac : Macs {
    private var demo = MacHost("demo", "MacBook Pro（デモ）", true)
    private val models = listOf(
        obj("provider" to "openai", "id" to "gpt-6", "name" to "GPT-6"),
        obj("provider" to "anthropic", "id" to "claude-sonnet-5", "name" to "Claude Sonnet 5"),
        obj("provider" to "claude-code", "id" to "default", "name" to "Default (recommended)"),
        obj("provider" to "codex", "id" to "gpt-6-astra", "name" to "GPT-6 Astra"),
        obj("provider" to "codex", "id" to "gpt-6-luna", "name" to "GPT-6 Luna"),
        obj("provider" to "antigravity", "id" to "gemini-3-pro-high", "name" to "Gemini 3 Pro (High)"),
    ) + listOf("Nova 2 Lite", "Nova Lite", "Nova Micro", "Nova Pro", "Claude Haiku 5.5", "Claude Opus 5.5").map {
        obj("provider" to "amazon-bedrock", "id" to it.lowercase().replace(' ', '-'), "name" to it)
    } + listOf(
        obj("provider" to "google", "id" to "gemini-3-pro", "name" to "Gemini 3 Pro"),
    )
    private val allowed = mutableListOf(
        obj("id" to "r1", "folder" to PI, "command" to "cargo test --offline", "created_at" to 0),
    )
    private val sessions = mutableListOf(
        DemoSession("1", PROJECT, "README に起動手順を追加", agent = "claude-code").apply {
            add("user", "README に Android の起動手順を追加してください。")
            add("assistant", "変更案を作りました。差分をご確認ください。")
            state = "waiting"
            approval = obj(
                "id" to "edit", "tool" to "edit", "folder" to PROJECT,
                "detail" to "README.md にインストール手順を追加", "diff" to PATCH,
                "complete" to true, "can_allow_session" to false,
                "expires_at" to System.currentTimeMillis() + 600_000L,
            )
        },
        DemoSession("2", PI, "テストの結果を確認").apply {
            add("user", "テストの結果を教えてください。")
            tool("read", "crates/pi/src/session.rs", "pub struct Session { … }")
            tool("bash", "cd $PI && rg -n 'fn approve' crates", "crates/pi/src/approval.rs:42:fn approve()")
            tool("bash", "cd $PI && cargo test --offline", "error: could not find Cargo.lock", "failed")
            tool("edit", "crates/pi/src/approval.rs", "", diff = "@@ -42 +42 @@\n-fn approve()\n+pub fn approve()")
            add("assistant", "見つからなかった Cargo.lock を作り直して、もう一度テストします。")
            tool("bash", "cd $PI && cargo test --offline", "test result: ok. 12 passed; 0 failed")
            add("assistant", "デモのテストはすべて成功しました。")
        },
        DemoSession("3", PROJECT, "ログイン画面の文言を直す",
            obj("job" to "demo", "pull_request" to "https://github.com/quantum-box/tachyon-ai/pulls")).apply {
            add("user", "ログイン画面の文言を直してください。")
            tool("edit", "LoginScreen.kt", "", diff = "@@ -1 +1 @@\n-Sign in\n+ログイン")
            add("assistant", "文言を直しました。")
        },
        DemoSession("5", WORKTREE, "ログインのテストを追加", agent = "codex").apply {
            add("user", "ログインのテストを追加してください。")
            add("assistant", "テストを追加しました。")
        },
        DemoSession("4", "/private/var/folders/ab/T/gpt-6.d", "Reply with OK").apply {
            add("user", "Reply with OK")
            add("assistant", "OK")
        },
    )

    override suspend fun hosts() = listOf(demo)
    override suspend fun pair(link: RemoteLink, confirm: (String) -> Unit) {
        throw ApiError("デモでは実際の Mac を登録できません。")
    }

    override suspend fun remove(host: String) {
        demo = demo.copy(paired = false)
    }

    override suspend fun continueWork(job: String, text: String, request: String) {}

    override suspend fun connect(host: String): MacPeer {
        check(demo.paired && demo.id == host)
        return Peer(CoroutineScope(currentCoroutineContext()))
    }

    private inner class Peer(private val scope: CoroutineScope) : MacPeer {
        private val inbox = Channel<JSONObject>(Channel.UNLIMITED)
        override suspend fun receive() = inbox.receive()
        override fun close() {
            sessions.forEach {
                it.job?.cancel()
                if (it.state == "running") it.state = "idle"
            }
            inbox.cancel()
        }

        private fun update(event: JSONObject) {
            inbox.trySend(obj("event" to event))
        }

        private fun DemoSession.event(data: JSONObject) {
            inbox.trySend(obj("session" to id, "epoch" to "demo", "seq" to ++seq, "event" to data))
        }

        private fun DemoSession.status(value: String) {
            state = value
            event(obj("type" to "state", "state" to value))
            update(obj("type" to "sessions"))
        }

        private fun DemoSession.line(kind: String, text: String) {
            event(obj("type" to "item", "item" to add(kind, text)))
        }

        private fun DemoSession.prompt(text: String) {
            job?.cancel()
            line("user", text)
            status("running")
            job = scope.launch {
                delay(1_000)
                repeat(2) {
                    tool("bash", "cd $folder && git status --short", "", "running")
                    event(obj("type" to "item", "item" to items.last()))
                    delay(700)
                    event(obj("type" to "item", "item" to items.last().put("status", "done")))
                    delay(300)
                }
                line("assistant", "デモの依頼を受け取りました。実際の Mac では何も実行していません。")
                status("idle")
            }
        }

        override suspend fun send(message: JSONObject) {
            val method = message.getString("method")
            val params = message.getJSONObject("params")
            val result = JSONObject()
            when (method) {
                "hello" -> {
                    result.put("protocol", 1).put("aiReview", true).put("model_selection", true).put("mode_selection", true).put("session_archive", true).put("allow_always", true).put("folders", JSONArray(listOf(PROJECT, PI).map {
                        obj("path" to it, "name" to it.substringAfterLast('/'), "new_worktree" to true)
                    }))
                    update(obj("type" to "power", "power" to obj("percent" to 78, "plugged" to false)))
                }
                "sessions.list" -> result.put("sessions", JSONArray(sessions
                    .filter { it.archived == params.optBoolean("archived") }.map { it.summary() }))
                "session.create", "session.createWithModel" -> {
                    val text = params.getString("text")
                    val session = DemoSession((sessions.size + 1).toString(), if (params.optBoolean("worktree")) WORKTREE else params.getString("folder"), text.take(32))
                    session.mode = params.optString("mode", "ai")
                    if (method == "session.createWithModel") session.model = params.getString("id")
                    sessions.add(0, session)
                    session.prompt(text)
                    result.put("session", session.id)
                }
                "rules.list" -> result.put("rules", JSONArray(allowed))
                "rules.remove" -> allowed.removeAll { it.getString("id") == params.getString("rule") }
                "models.list", "models.forFolder" -> result.put("models", JSONArray(models)).put("current", models.first())
                else -> with(sessions.first { it.id == params.getString("session") }) {
                    when (method) {
                        "session.open" -> withMode(result).put("session", summary()).put("reset", true)
                            .put("epoch", "demo").put("seq", seq)
                            .put("model", models.first { it.getString("id") == model })
                            .put("approvals", JSONArray(listOfNotNull(approval))).put("items", JSONArray(items))
                        "session.model" -> {
                            model = params.getString("id")
                            val selected = models.first { it.getString("id") == model }
                            event(JSONObject(selected.toString()).put("type", "model"))
                        }
                        "session.mode" -> {
                            mode = params.getString("mode")
                            event(withMode(obj("type" to "mode")))
                        }
                        "session.prompt" -> prompt(params.getString("text"))
                        "session.diff" -> result.put("diff", change).put("truncated", false)
                        "session.abort", "approval.answer" -> {
                            job?.cancel()
                            val pending = approval
                            if (pending != null) {
                                approval = null
                                event(obj("type" to "approval_done", "id" to pending.getString("id")))
                                if (params.optString("decision", "deny") == "deny") {
                                    line("assistant", "変更を見送りました。")
                                } else {
                                    change = PATCH
                                    line("assistant", "デモの README を更新しました。")
                                }
                            } else line("notice", "作業を停止しました。")
                            status("idle")
                        }
                        "session.archive" -> {
                            archived = params.getBoolean("archived")
                            update(obj("type" to "sessions"))
                        }
                        "session.delete" -> {
                            sessions.remove(this)
                            update(obj("type" to "sessions"))
                        }
                        "session.close" -> Unit
                        else -> error("Unknown demo method")
                    }
                }
            }
            inbox.send(obj("id" to message.getString("id"), "result" to result))
        }
    }
}
