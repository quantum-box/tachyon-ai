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
}
