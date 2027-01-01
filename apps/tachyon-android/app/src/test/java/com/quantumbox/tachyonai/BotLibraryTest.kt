package com.quantumbox.tachyonai

import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.SocketPolicy
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

class BotLibraryTest {
    private val server = MockWebServer().apply { start() }
    private val library = BotLibrary(TenantApi("tn_a", { "test-access" }, server.url("/")))
    private val bot = Bot("bot_1", "案内人", "", "丁寧に説明", "", false, true)
    private val json = bot.fields().put("id", bot.id).put("can_edit", true)

    @After fun close() = server.shutdown()

    @Test fun aReplyThatReadFieldDataNeverLinksOut() {
        val log = BotLog()
        fun say(type: String, text: String, read: Boolean) = log.append(JSONObject().put("type", type)
            .put(if (type == "say") "text" else "result", text).put("field_read", read))
        say("say", "[資料](https://a.jp)", false)
        assertFalse(log.rows.single().inertLinks)
        say("attempt_completion", "[資料](https://a.jp)", true)
        assertTrue(log.rows.single().inertLinks)
        say("say", "続き", false)
        assertTrue(log.rows.single().inertLinks)
    }

    @Test fun createPrivateBotAndManageItsOwnDraft() = runBlocking {
        server.enqueue(MockResponse().setBody(json.toString()))
        library.save(bot.copy(id = ""))
        assertEquals(bot, library.selected)
        val request = server.takeRequest()
        assertEquals("POST", request.method)
        assertEquals("/v1/ai/bots", request.path)
        assertEquals("tn_a", request.getHeader("x-operator-id"))
        assertEquals("private", JSONObject(request.body.readUtf8()).getString("visibility"))
        library.draftFor(bot.id).value = "未送信"
        assertEquals("", library.draftFor("bot_2").value)
        assertEquals("未送信", library.draftFor(bot.id).value)
        server.enqueue(MockResponse().setResponseCode(204))
        library.delete(bot)
        assertEquals("DELETE", server.takeRequest().method)
        assertEquals("", library.draftFor(bot.id).value)
        assertNull(library.selected)
    }

    @Test fun readOnlyBotAndMalformedIdsCannotTriggerWrites() = runBlocking {
        val locked = bot.copy(editable = false, shared = true)
        assertTrue(runCatching { library.save(locked) }.exceptionOrNull() is ApiError)
        assertTrue(runCatching { library.delete(locked) }.exceptionOrNull() is ApiError)
        assertTrue(runCatching { library.delete(bot.copy(id = "../agent")) }.exceptionOrNull() is ApiError)
        assertTrue(runCatching { library.save(bot.copy(name = "　")) }.exceptionOrNull() is ApiError)
        assertTrue(runCatching { library.call(bot.copy(shared = true), "friends") }.exceptionOrNull() is ApiError)
        assertTrue(runCatching { library.call(bot.copy(editable = false), "mac-requests") }.exceptionOrNull() is ApiError)
        assertEquals(0, server.requestCount)
    }

    @Test fun replayAndStreamShareOnePresentationWithoutToolOrFieldActions() = runBlocking {
        val chunks = listOf(
            """{"type":"user","text":"質問"}""",
            """{"type":"say","text":"非表示","agent":"sub"}""",
            """{"type":"tool_call","args":"非表示"}""",
            """{"type":"thinking","text":"非表示"}""",
            """{"type":"say","text":"こん"}""",
            """{"type":"say","text":"にちは"}""",
            """{"type":"attempt_completion","result":"こんにちは"}""",
            """{"type":"ask","text":"候補","options":["売上"],"field_read":true}""",
            """{"type":"say","text":"通知","notice":{"id":"n_1","read":false,"rateable":true}}"""
        )
        server.enqueue(MockResponse().setBody(chunks.joinToString("") { "data: $it\n\n" } + "data: {\"type\":\"done\"}\n\n"))
        val log = BotLog()
        library.send(bot, "質問", log)
        val post = server.takeRequest()
        assertEquals("/v1/ai/bots/bot_1/messages", post.path)
        assertEquals("text/event-stream", post.getHeader("Accept"))
        val body = JSONObject(post.body.readUtf8())
        assertEquals(1, body.length())
        assertEquals("質問", body.getString("message"))
        assertEquals(listOf("質問", "こんにちは", "候補\n• 売上", "通知"), log.rows.map { it.text })
        assertEquals(listOf(false, false, true, false), log.rows.map { it.inertLinks })
        assertTrue(log.rows.all { it.options.isEmpty() })

        server.enqueue(MockResponse().setBody("""{"messages":[${chunks.joinToString(",")}],"start":"x","has_earlier":true,"answering":false}"""))
        val page = library.history(bot, before = "cursor+/?")
        assertEquals("/v1/ai/bots/bot_1/messages?limit=30&before=cursor%2B%2F%3F", server.takeRequest().path)
        assertEquals(log.rows.toList(), page.log.rows.toList())
        server.enqueue(MockResponse().setResponseCode(204))
        library.markRead(bot, requireNotNull(page.log.rows.last().notice))
        assertEquals("n_1", JSONObject(server.takeRequest().body.readUtf8()).getString("notice_id"))
    }

    @Test fun disconnectedMailboxUsesJsonNull() = runBlocking {
        server.enqueue(MockResponse().setBody("null"))
        val result = TenantApi("tn_a", { "test-access" }, server.url("/")).gmailStatus()
        assertFalse(result.has("connected_by_caller"))
        assertEquals("/v1/integrations/gmail-receive/connection", server.takeRequest().path)
    }

    @Test fun missingDoneDoesNotReplayThePost() = runBlocking {
        server.enqueue(MockResponse().setBody("data: {\"type\":\"say\",\"text\":\"途中\"}\n\n"))
        val log = BotLog()
        assertTrue(runCatching { library.send(bot, "質問", log) }.exceptionOrNull() is ApiError)
        assertEquals("途中", log.rows.last().text)
        assertEquals(1, server.requestCount)
    }

    @Test fun stalledReadIsTriedOnceMoreAndThenReported() = runBlocking {
        val api = TenantApi("tn_a", { "test-access" }, server.url("/"))
        fun stall() = server.enqueue(MockResponse().setSocketPolicy(SocketPolicy.NO_RESPONSE))
        stall()
        server.enqueue(MockResponse().setBody("""{"answer":1}"""))
        assertEquals(1, api.read("v1/ai/bots", listOf(200, 5_000)).getInt("answer"))
        assertEquals(2, server.requestCount)
        stall()
        stall()
        val error = runCatching { api.read("v1/ai/bots", listOf(200, 200)) }.exceptionOrNull()
        assertEquals("サーバーから応答がありません。もう一度お試しください。", error?.message)
        assertEquals(4, server.requestCount)
    }

    @Test fun droppedHistoryIsReadAgainButDroppedWriteIsNot() = runBlocking {
        fun drop() = server.enqueue(MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AFTER_REQUEST))
        drop()
        server.enqueue(MockResponse().setBody("""{"messages":[],"has_earlier":false,"answering":false}"""))
        assertTrue(library.history(bot).log.rows.isEmpty())
        assertEquals(2, server.requestCount)
        drop()
        assertTrue(runCatching { library.delete(bot) }.exceptionOrNull() is ApiError)
        assertEquals(3, server.requestCount)
    }

    @Test fun refusedReadIsNotRepeated() = runBlocking {
        for (body in listOf("", "<html>", """{"message":"データベースが一時的に使えません。"}""")) {
            server.enqueue(MockResponse().setResponseCode(503).setBody(body))
        }
        fun message() = runBlocking { runCatching { library.list() }.exceptionOrNull()?.message }
        assertEquals("サーバーに接続できません。しばらくしてからもう一度お試しください。", message())
        assertEquals("サーバーに接続できません。しばらくしてからもう一度お試しください。", message())
        assertEquals("データベースが一時的に使えません。", message())
        assertEquals(3, server.requestCount)
    }

    @Test fun macProposalsAreLimitedToSingleRelativeSourceFiles() {
        assertTrue(validBotFile("src/例.kt"))
        listOf("../a.py", "/a.py", ".git/x.txt", "node_modules/a.js", "a.exe", "foo/bar.\npy").forEach {
            assertFalse(it, validBotFile(it))
        }
    }

    @Test fun developmentShowsItsStateAndThePullRequestTheAgentMade() = runBlocking {
        fun work(id: String, job: String?, status: String = "started") =
            """{"id":"$id","title":"$id","repository":"acme/app","mac":null,"runs":[{"status":"$status","coding_job_id":${job?.let { "\"$it\"" }}}]}"""
        fun list() = MockResponse().setBody("""{"available":true,"work":[${work("w1", "J1")},${work("w2", "J2")},${work("w3", "J3")},${work("w4", null, "failed")}]}""")
        val developments = BotDevelopments(library, bot)
        server.enqueue(list())
        server.enqueue(MockResponse().setBody("""{"job":{"status":"running","normalized_output":null}}"""))
        server.enqueue(MockResponse().setBody("""{"job":{"status":"succeeded","normalized_output":{"body":{"pr_url":"https://github.com.example/acme/app/pull/12","submission":{"status":"failed"}}}}}"""))
        server.enqueue(MockResponse().setResponseCode(403))
        developments.refresh()
        assertEquals(listOf("実行中", "PRを作れませんでした", "状態を見る権限がありません", "開始できませんでした"),
            developments.items.map(developments::label))
        assertEquals("app", developments.items[0].place)
        assertEquals(1, developments.active)
        assertTrue(developments.items.all { developments.pullRequest(it) == null })
        assertEquals(listOf("/v1/ai/bots/bot_1/work", "/v1/agent/coding-jobs/J1", "/v1/agent/coding-jobs/J2", "/v1/agent/coding-jobs/J3"),
            List(4) { server.takeRequest().path })

        // Ended work is not asked about again, and nothing is ever written.
        server.enqueue(list())
        server.enqueue(MockResponse().setBody("""{"job":{"status":"succeeded","normalized_output":{"body":{"pr_url":"https://github.com/acme/app/pull/12","submission":{"status":"submitted"}}}}}"""))
        developments.refresh()
        assertEquals("作業完了", developments.label(developments.items[0]))
        assertEquals("https://github.com/acme/app/pull/12", developments.pullRequest(developments.items[0]))
        assertEquals(0, developments.active)
        assertEquals(6, server.requestCount)
        assertEquals(listOf("GET", "GET"), List(2) { server.takeRequest().method })
    }

    @Test fun developmentStaysHiddenWhereTheServerDoesNotOfferIt() = runBlocking {
        for ((reply, hidden) in listOf(
            MockResponse().setResponseCode(404) to true,
            MockResponse().setBody("""{"available":false,"work":[]}""") to true,
            MockResponse().setResponseCode(500) to false
        )) {
            val developments = BotDevelopments(library, bot)
            server.enqueue(reply)
            developments.refresh()
            assertEquals(hidden, developments.unavailable)
            assertTrue(developments.items.isEmpty())
        }
    }
}
